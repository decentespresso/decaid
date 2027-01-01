import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/scale_preference.dart';
import 'package:reaprime/src/plugins/plugin_device_contract.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

const _appOrigin = 'http://localhost:8080';

typedef DeviceSettingsLauncher = Future<bool> Function(Uri uri);

class DeviceManagementPage extends StatefulWidget {
  const DeviceManagementPage({
    super.key,
    required this.settingsController,
    required this.deviceController,
    required this.isPluginRuntimeActive,
    this.settingsLauncher,
  });

  static const routeName = '/devices';

  final SettingsController settingsController;
  final DeviceController deviceController;
  final bool Function(String pluginId) isPluginRuntimeActive;
  final DeviceSettingsLauncher? settingsLauncher;

  @override
  State<DeviceManagementPage> createState() => _DeviceManagementPageState();
}

class _DeviceManagementPageState extends State<DeviceManagementPage> {
  late StreamSubscription<List<Device>> _deviceSubscription;
  final List<StreamSubscription<DeviceInformation?>>
  _deviceInformationSubscriptions = [];
  List<Device> _devices = [];

  @override
  void initState() {
    super.initState();
    _devices = widget.deviceController.devices;
    _syncDeviceInformationSubscriptions();
    _deviceSubscription = widget.deviceController.deviceStream.listen((
      devices,
    ) {
      if (mounted) {
        setState(() => _devices = devices);
        _syncDeviceInformationSubscriptions();
      }
    });
  }

  @override
  void dispose() {
    _deviceSubscription.cancel();
    for (final subscription in _deviceInformationSubscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  List<Device> get _machines =>
      _devices.where((d) => d.type == DeviceType.machine).toList();

  List<Device> get _scales =>
      _devices.where((d) => d.type == DeviceType.scale).toList();

  List<Device> get _grinders =>
      _devices.where((d) => d.type == DeviceType.grinder).toList();

  List<Device> get _otherSettingsDevices => _devices
      .where(
        (d) =>
            d.type != DeviceType.machine &&
            d.type != DeviceType.scale &&
            d.type != DeviceType.grinder &&
            _surfaceHrefs(d).isNotEmpty,
      )
      .toList();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.devices)),
      body: ListenableBuilder(
        listenable: widget.settingsController,
        builder: (context, _) {
          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  _buildSection(
                    title: context.l10n.autoConnectMachine,
                    icon: Icons.coffee_outlined,
                    devices: _machines,
                    selectedId: widget.settingsController.preferredMachineId,
                    emptyLabel: 'machines',
                    onSelected: (id) async {
                      await widget.settingsController.setPreferredMachineId(id);
                      if (mounted) _showSavedSnackbar();
                    },
                  ),
                  _buildSection(
                    title: context.l10n.autoConnectScale,
                    icon: Icons.scale_outlined,
                    devices: _scales,
                    selectedId: widget.settingsController.preferredScaleId,
                    emptyLabel: 'scales',
                    onSelected: (id) async {
                      await widget.settingsController.setPreferredScaleId(id);
                      if (!context.mounted) return;
                      if (widget.settingsController.preferredScaleId == id) {
                        _showSavedSnackbar();
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              context.l10n.unableToSaveScalePreference,
                            ),
                          ),
                        );
                      }
                    },
                  ),
                  _buildSection(
                    title: context.l10n.autoConnectGrinder,
                    icon: Icons.coffee_maker_outlined,
                    devices: _grinders,
                    selectedId:
                        widget.settingsController.preferredGrinderDeviceId,
                    emptyLabel: 'grinders',
                    onSelected: (id) async {
                      await widget.settingsController
                          .setPreferredGrinderDeviceId(id);
                      if (mounted) _showSavedSnackbar();
                    },
                  ),
                  if (_otherSettingsDevices.isNotEmpty)
                    _buildSection(
                      title: context.l10n.otherDeviceSettings,
                      icon: Icons.settings_outlined,
                      devices: _otherSettingsDevices,
                      selectedId: null,
                      emptyLabel: 'devices',
                      selectable: false,
                      onSelected: (_) async {},
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSection({
    required String title,
    required IconData icon,
    required List<Device> devices,
    required String? selectedId,
    required String emptyLabel,
    required Future<void> Function(String?) onSelected,
    bool selectable = true,
  }) {
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (selectable)
            _buildDeviceRadio(
              name: context.l10n.optionNone,
              subtitle: context.l10n.noAutoConnect,
              isSelected: selectedId == null,
              onTap: () => onSelected(null),
            ),
          if (selectedId == usbHdsScalePreference ||
              devices.any(
                (device) => scalePreferenceId(device) == usbHdsScalePreference,
              ))
            _buildDeviceRadio(
              name: 'Half Decent Scale (USB)',
              subtitle: context.l10n.noUsbSerialNumber,
              isSelected: selectedId == usbHdsScalePreference,
              onTap: () => onSelected(usbHdsScalePreference),
            ),
          if (devices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                context.l10n.noCurrentlyKnownConnectToDevicesFirst(
                  context.l10n.message(emptyLabel),
                ),
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(fontStyle: FontStyle.italic),
              ),
            )
          else
            ...devices
                .where(
                  (device) =>
                      scalePreferenceId(device) != usbHdsScalePreference,
                )
                .map(
                  (device) => _buildDeviceRadio(
                    name: device.name,
                    subtitle: _deviceSubtitle(device),
                    isSelected: selectable && selectedId == device.deviceId,
                    onTap: selectable
                        ? () => onSelected(device.deviceId)
                        : null,
                    showSelection: selectable,
                    trailing: _surfaceButtons(device),
                  ),
                ),
        ],
      ),
    );
  }

  void _syncDeviceInformationSubscriptions() {
    for (final subscription in _deviceInformationSubscriptions) {
      subscription.cancel();
    }
    _deviceInformationSubscriptions.clear();
    for (final device in _devices.whereType<DeviceInformationCapable>()) {
      _deviceInformationSubscriptions.add(
        device.deviceInformation.skip(1).listen((_) {
          if (mounted) setState(() {});
        }),
      );
    }
  }

  String _deviceSubtitle(Device device) {
    final lines = <String>[context.l10n.id(device.deviceId)];
    if (device case DeviceInformationCapable capable) {
      final firmwareVersion = capable.currentDeviceInformation?.firmwareVersion;
      if (firmwareVersion != null) {
        lines.add(context.l10n.firmware(firmwareVersion));
      }
      final batteryLevel = capable.currentDeviceInformation?.batteryLevel;
      if (batteryLevel != null) {
        lines.add(context.l10n.batteryDeviceReported(batteryLevel));
      }
    }
    return lines.join(' · ');
  }

  Widget _buildDeviceRadio({
    required String name,
    required String subtitle,
    required bool isSelected,
    required VoidCallback? onTap,
    bool showSelection = true,
    Widget? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          children: [
            if (showSelection)
              Icon(
                isSelected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 20,
                color: isSelected
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.onSurface
                          .withValues(alpha: 0.6),
              ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: isSelected
                          ? FontWeight.bold
                          : FontWeight.normal,
                    ),
                  ),
                  Text(subtitle, style: Theme.of(context).textTheme.labelSmall),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }

  Map<String, String> _surfaceHrefs(Device device) {
    if (device is! PluginDeviceAdapter) return const {};
    final authority = device.surfaceAuthority;
    if (authority == null ||
        !widget.isPluginRuntimeActive(authority.pluginId)) {
      return const {};
    }
    final hrefs = <String, String>{};
    for (final surface in authority.resolve(
      device.deviceId,
      deviceName: device.name,
    )) {
      hrefs.putIfAbsent(surface['role']!, () => surface['href']!);
    }
    return hrefs;
  }

  Widget? _surfaceButtons(Device device) {
    final hrefs = _surfaceHrefs(device);
    final buttons = [
      for (final (role, tooltip, icon) in [
        ('settings', context.l10n.deviceSettings, Icons.settings_outlined),
        (
          'diagnostics',
          context.l10n.deviceDiagnostics,
          Icons.monitor_heart_outlined,
        ),
      ])
        if (hrefs.containsKey(role))
          IconButton(
            tooltip: tooltip,
            icon: Icon(icon),
            onPressed: () => _openDeviceSurface(device, role),
          ),
    ];
    if (buttons.isEmpty) return null;
    return Row(mainAxisSize: MainAxisSize.min, children: buttons);
  }

  Future<void> _openDeviceSurface(Device device, String role) async {
    if (!widget.deviceController.devices.any(
      (current) => identical(current, device),
    )) {
      _showSurfaceError(role);
      return;
    }
    bool launched = false;
    try {
      final href = _surfaceHrefs(device)[role];
      if (href == null) {
        _showSurfaceError(role);
        return;
      }
      final uri = Uri.parse(_appOrigin).resolve(href);
      launched =
          await (widget.settingsLauncher?.call(uri) ??
              launchUrl(uri, mode: LaunchMode.inAppBrowserView));
    } catch (_) {
      launched = false;
    }
    if (mounted && !launched) _showSurfaceError(role);
  }

  void _showSurfaceError(String role) {
    if (!mounted) return;
    final message = switch (role) {
      'diagnostics' => context.l10n.unableToOpenDeviceDiagnostics,
      _ => context.l10n.unableToOpenDeviceSettings,
    };
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _showSavedSnackbar() {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(context.l10n.preferenceSavedTakesEffectOnNextApp),
          duration: Duration(seconds: 3),
        ),
      );
  }
}
