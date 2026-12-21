import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/launcher/launcher_scan_page.dart';
import 'package:reaprime/src/launcher/launcher_view.dart';
import 'package:reaprime/src/services/mcp/mcp_server_service.dart';
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/settings/data_management_page.dart';
import 'package:reaprime/src/settings/device_management_page.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart'
    show photoFrameIntervalPresets;
import 'package:reaprime/src/settings/settings_view.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/photo_frame_transition.dart';
import 'package:reaprime/src/tablet_ui/panels/qr_code_view.dart';
import 'package:reaprime/src/tablet_ui/panels/weather_panel.dart';

enum SettingsTab {
  googlePhotos('Google Photos', LucideIcons.images),
  appearance('Appearance', LucideIcons.palette),
  screensaver('Screensaver', LucideIcons.monitor),
  weather('Weather', LucideIcons.cloudSun),
  devices('Devices', LucideIcons.bluetooth),
  aiAgents('AI Agents', LucideIcons.bot),
  system('System', LucideIcons.cpu);

  final String label;
  final IconData icon;
  const SettingsTab(this.label, this.icon);
}

class SettingsPanel extends StatefulWidget {
  final SettingsController settingsController;
  final GooglePhotosPickerService? photosService;
  final WeatherService? weatherService;
  final McpServerService? mcpServerService;
  final MachineReadiness readiness;
  final String? machineName;
  final bool scaleConnected;
  final double? scaleWeight;
  final DateTime now;
  final VoidCallback onBack;
  final VoidCallback onWakeMachine;
  final VoidCallback onSleepMachine;
  final VoidCallback onShowPhotoFrame;
  final ValueChanged<String> onOpenRoute;
  final SettingsTab initialTab;

  const SettingsPanel({
    super.key,
    required this.settingsController,
    required this.photosService,
    required this.weatherService,
    required this.mcpServerService,
    required this.readiness,
    required this.machineName,
    required this.scaleConnected,
    required this.scaleWeight,
    required this.now,
    required this.onBack,
    required this.onWakeMachine,
    required this.onSleepMachine,
    required this.onShowPhotoFrame,
    required this.onOpenRoute,
    this.initialTab = SettingsTab.googlePhotos,
  });

  @override
  State<SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<SettingsPanel> {
  late SettingsTab _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    return DialPanelScaffold(
      key: const Key('settings-panel'),
      title: 'Settings',
      onBack: widget.onBack,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 246,
            child: ListView(
              children: [
                for (final tab in SettingsTab.values)
                  DialSelectableTile(
                    key: Key('settings-tab-${tab.name}'),
                    title: tab.label,
                    selected: tab == _tab,
                    onTap: () => setState(() => _tab = tab),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 27),
          Expanded(
            child: KeyedSubtree(
              key: Key('settings-content-${_tab.name}'),
              child: _buildTab(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTab() => switch (_tab) {
    SettingsTab.googlePhotos => _GooglePhotosTab(
      service: widget.photosService,
      onShowPhotoFrame: widget.onShowPhotoFrame,
    ),
    SettingsTab.appearance => _AppearanceTab(
      settings: widget.settingsController,
      now: widget.now,
    ),
    SettingsTab.screensaver => _ScreensaverTab(
      settings: widget.settingsController,
    ),
    SettingsTab.weather => _WeatherTab(service: widget.weatherService),
    SettingsTab.devices => _DevicesTab(panel: widget),
    SettingsTab.aiAgents => _AiAgentsTab(
      settings: widget.settingsController,
      server: widget.mcpServerService,
    ),
    SettingsTab.system => _SystemTab(
      settings: widget.settingsController,
      onOpenRoute: widget.onOpenRoute,
    ),
  };
}

class _TabBody extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? action;
  final List<Widget> children;

  const _TabBody({
    required this.title,
    required this.children,
    this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: DialSectionTitle(title)),
              ?action,
            ],
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                subtitle!,
                style: TextStyle(color: theme.muted, fontSize: 15),
              ),
            ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}

class _GooglePhotosTab extends StatefulWidget {
  final GooglePhotosPickerService? service;
  final VoidCallback onShowPhotoFrame;

  const _GooglePhotosTab({
    required this.service,
    required this.onShowPhotoFrame,
  });

  @override
  State<_GooglePhotosTab> createState() => _GooglePhotosTabState();
}

class _GooglePhotosTabState extends State<_GooglePhotosTab> {
  final TextEditingController _clientId = TextEditingController();
  final TextEditingController _clientSecret = TextEditingController();
  bool _showCustomOAuth = false;

  @override
  void dispose() {
    _clientId.dispose();
    _clientSecret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    if (service == null) {
      return const _TabBody(
        title: 'Google Photos',
        subtitle: 'Photo frame uses the built-in landscapes on this device.',
        children: [],
      );
    }
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => _TabBody(
        title: 'Google Photos',
        subtitle: _status(service),
        action: DialPillButton(
          key: const Key('photos-show-frame'),
          label: 'Show frame',
          icon: LucideIcons.image,
          height: 44,
          fontSize: 16,
          onPressed: widget.onShowPhotoFrame,
        ),
        children: [
          if (service.lastError != null) _ErrorText(service.lastError!),
          ..._accountSection(service),
          const SizedBox(height: 16),
          ..._librarySection(service),
        ],
      ),
    );
  }

  String _status(GooglePhotosPickerService service) {
    if (!service.isConfigured) return 'Add a Google OAuth client ID to begin.';
    if (!service.isSignedIn) return 'Not signed in';
    return 'Signed in · Picker API';
  }

  List<Widget> _relayConnectSection(GooglePhotosPickerService service) {
    final theme = DialThemeScope.of(context);
    final challenge = service.pendingRelayConnect;
    if (challenge != null) {
      return [
        _QrInstructions(
          data: challenge.qrUrl.toString(),
          heading: 'Connect Google Photos',
          body:
              'Scan once with your phone to sign in and pick photos. '
              'Tap Done in Google Photos and they will appear here.',
          onCancel: service.cancelRelayConnect,
        ),
      ];
    }
    return [
      Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Align(
          alignment: Alignment.centerLeft,
          child: DialPillButton(
            key: const Key('photos-relay-connect'),
            label: 'Connect & Pick Photos',
            icon: LucideIcons.qrCode,
            gradient: [theme.accent, theme.accent],
            ink: theme.accentInk,
            onPressed: () => _guard(service.startRelayConnect),
          ),
        ),
      ),
      const SizedBox(height: 8),
      _customOAuthToggle(),
      if (_showCustomOAuth) ..._customOAuthForm(service),
    ];
  }

  List<Widget> _customOAuthForm(GooglePhotosPickerService service) {
    final theme = DialThemeScope.of(context);
    return [
      const SizedBox(height: 6),
      TextField(
        key: const Key('photos-client-id'),
        controller: _clientId,
        style: TextStyle(color: theme.foreground, fontSize: 16),
        decoration: _fieldDecoration(theme, 'OAuth client ID'),
      ),
      const SizedBox(height: 10),
      TextField(
        key: const Key('photos-client-secret'),
        controller: _clientSecret,
        obscureText: true,
        style: TextStyle(color: theme.foreground, fontSize: 16),
        decoration: _fieldDecoration(theme, 'Client secret (optional)'),
      ),
      const SizedBox(height: 10),
      Align(
        alignment: Alignment.centerRight,
        child: DialPillButton(
          key: const Key('photos-save-client'),
          label: 'Save client ID',
          gradient: [theme.accent, theme.accent],
          ink: theme.accentInk,
          onPressed: () => _guard(() => _saveCustomClient(service)),
        ),
      ),
    ];
  }

  Future<void> _saveCustomClient(GooglePhotosPickerService service) async {
    await service.configureOAuth(
      clientId: _clientId.text,
      clientSecret: _clientSecret.text,
    );
    if (!mounted) return;
    _clientSecret.clear();
    setState(() => _showCustomOAuth = false);
  }

  Future<void> _resetOAuthConfiguration(
    GooglePhotosPickerService service,
  ) async {
    await service.resetOAuthConfiguration();
    if (!mounted) return;
    _clientId.clear();
    _clientSecret.clear();
  }

  Widget _customOAuthToggle() {
    final theme = DialThemeScope.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const Key('photos-custom-oauth-toggle'),
        style: TextButton.styleFrom(foregroundColor: theme.muted),
        onPressed: () => setState(() => _showCustomOAuth = !_showCustomOAuth),
        icon: Icon(
          _showCustomOAuth ? LucideIcons.chevronUp : LucideIcons.chevronDown,
          size: 16,
        ),
        label: const Text('Advanced / Custom OAuth client'),
      ),
    );
  }

  List<Widget> _accountSection(GooglePhotosPickerService service) {
    final theme = DialThemeScope.of(context);
    if (!service.isConfigured) return _customOAuthForm(service);
    if (!service.isSignedIn && service.usesRelay) {
      return _relayConnectSection(service);
    }
    final challenge = service.pendingDeviceSignIn;
    if (!service.isSignedIn) {
      final usingBuildDefault =
          service.hasBuildDefaultOAuthConfig && !service.hasCustomOAuthOverride;
      return [
        if (!usingBuildDefault)
          DialSettingRow(
            title: 'Client ID',
            subtitle: service.clientId,
            trailing: DialPillButton(
              key: const Key('photos-change-client'),
              label: service.hasBuildDefaultOAuthConfig
                  ? 'Use default'
                  : 'Change',
              height: 40,
              fontSize: 15,
              onPressed: () => _guard(() => _resetOAuthConfiguration(service)),
            ),
          ),
        if (challenge == null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: DialPillButton(
                key: const Key('photos-sign-in'),
                label: usingBuildDefault
                    ? 'Connect Google Photos'
                    : 'Sign in with Google',
                icon: LucideIcons.qrCode,
                gradient: [theme.accent, theme.accent],
                ink: theme.accentInk,
                onPressed: () => _guard(service.startDeviceSignIn),
              ),
            ),
          )
        else
          _QrInstructions(
            data: challenge.verificationUriComplete.toString(),
            heading: 'Enter code ${challenge.userCode}',
            body:
                'Scan the code or open ${challenge.verificationUrl} on your phone, then enter the code above.',
            onCancel: service.cancelDeviceSignIn,
          ),
        if (usingBuildDefault && challenge == null) ...[
          const SizedBox(height: 8),
          _customOAuthToggle(),
          if (_showCustomOAuth) ..._customOAuthForm(service),
        ],
      ];
    }
    final session = service.activePickerSession;
    return [
      Row(
        children: [
          DialPillButton(
            key: const Key('photos-choose'),
            label: 'Choose photos',
            icon: LucideIcons.images,
            gradient: [theme.accent, theme.accent],
            ink: theme.accentInk,
            onPressed: session != null && !session.isComplete
                ? null
                : () => _guard(service.startPickerSession),
          ),
          const Spacer(),
          DialPillButton(
            label: 'Sign out',
            icon: LucideIcons.logOut,
            height: 44,
            fontSize: 15,
            onPressed: () => _guard(service.signOut),
          ),
        ],
      ),
      if (session != null && !session.isComplete)
        _QrInstructions(
          data: session.pickerUri.toString(),
          heading: session.isPolling
              ? 'Waiting for your selection...'
              : 'Open Google Photos',
          body: session.statusMessage,
          onCancel: () => _guard(service.cancelPickerSession),
        )
      else if (session != null)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            session.statusMessage,
            style: TextStyle(color: theme.muted, fontSize: 15),
          ),
        ),
    ];
  }

  List<Widget> _librarySection(GooglePhotosPickerService service) {
    final theme = DialThemeScope.of(context);
    final photos = service.cachedPhotos;
    final megabytes = service.totalCacheBytes / (1024 * 1024);
    return [
      DialCaption(
        '${photos.length} photos saved offline · 1280 × 800 · ${megabytes.toStringAsFixed(1)} MB',
      ),
      const SizedBox(height: 10),
      if (photos.isEmpty)
        Text(
          'No photos yet. The frame shows built-in landscapes until you choose some.',
          style: TextStyle(color: theme.muted, fontSize: 15),
        )
      else
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final photo in photos.take(24))
              _PhotoThumb(
                photo: photo,
                current: photo.id == service.currentPhoto?.id,
                onRemove: () => _guard(() => service.removePhoto(photo.id)),
              ),
          ],
        ),
      const SizedBox(height: 8),
      DialSettingRow(
        title: 'Pause slideshow',
        trailing: DialSwitch(
          value: service.isPaused,
          onChanged: (_) => service.togglePause(),
        ),
      ),
      DialSettingRow(
        title: 'Clear photo cache',
        subtitle: 'Removes every downloaded photo from this tablet.',
        trailing: DialPillButton(
          key: const Key('photos-clear'),
          label: 'Clear',
          icon: LucideIcons.trash2,
          height: 42,
          fontSize: 15,
          onPressed: photos.isEmpty ? null : () => _guard(service.clearCache),
        ),
      ),
    ];
  }

  Future<void> _guard(Future<Object?> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

InputDecoration _fieldDecoration(DialTheme theme, String hint) =>
    InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: theme.muted),
      filled: true,
      fillColor: theme.soft,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: theme.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: theme.border),
      ),
    );

class _ErrorText extends StatelessWidget {
  final String text;

  const _ErrorText(this.text);

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(text, style: TextStyle(color: theme.danger, fontSize: 14)),
    );
  }
}

class _QrInstructions extends StatelessWidget {
  final String data;
  final String heading;
  final String body;
  final VoidCallback onCancel;

  const _QrInstructions({
    required this.data,
    required this.heading,
    required this.body,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          QrCodeView(key: const Key('photos-qr'), data: data, size: 168),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  heading,
                  style: TextStyle(
                    color: theme.foreground,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(body, style: TextStyle(color: theme.muted, fontSize: 15)),
                const SizedBox(height: 12),
                DialPillButton(
                  label: 'Cancel',
                  height: 42,
                  fontSize: 15,
                  onPressed: onCancel,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PhotoThumb extends StatelessWidget {
  final CachedPhoto photo;
  final bool current;
  final VoidCallback onRemove;

  const _PhotoThumb({
    required this.photo,
    required this.current,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Stack(
      children: [
        Container(
          width: 112,
          height: 70,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: current ? theme.accent : theme.border,
              width: current ? 2 : 1,
            ),
          ),
          child: Image.file(
            File(photo.localPath),
            fit: BoxFit.cover,
            cacheWidth: 224,
            errorBuilder: (context, error, stackTrace) =>
                ColoredBox(color: theme.soft),
          ),
        ),
        Positioned(
          right: 2,
          top: 2,
          child: GestureDetector(
            onTap: onRemove,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: const BoxDecoration(
                color: Color(0x99000000),
                shape: BoxShape.circle,
              ),
              child: const Icon(LucideIcons.x, size: 14, color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}

class _AppearanceTab extends StatelessWidget {
  final SettingsController settings;
  final DateTime now;

  const _AppearanceTab({required this.settings, required this.now});

  @override
  Widget build(BuildContext context) {
    final resolved = resolveDialFinish(
      storedFinish: settings.dialThemeFinish,
      autoDayNight: settings.dialAutoDayNight,
      now: now,
    );
    return _TabBody(
      title: 'Appearance',
      subtitle: settings.dialAutoDayNight
          ? 'Auto Day/Night is on · showing ${resolved.label}'
          : 'Dial finish',
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final finish in DialFinish.values)
              _FinishSwatch(
                finish: finish,
                selected:
                    !settings.dialAutoDayNight &&
                    settings.dialThemeFinish == finish.wireName,
                onTap: () async {
                  await settings.setDialAutoDayNight(false);
                  await settings.setDialThemeFinish(finish.wireName);
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        DialSettingRow(
          title: 'Auto Day/Night',
          subtitle: 'White glass from 7 AM, Dark glass from 7 PM',
          trailing: DialSwitch(
            key: const Key('appearance-auto-day-night'),
            value: settings.dialAutoDayNight,
            onChanged: settings.setDialAutoDayNight,
          ),
        ),
      ],
    );
  }
}

class _ScreensaverTab extends StatelessWidget {
  final SettingsController settings;

  const _ScreensaverTab({required this.settings});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final interval = settings.photoFrameIntervalSeconds;
        final transition = settings.photoFrameTransition;
        final shuffle = settings.photoFrameShuffle;
        final fillMode = settings.photoFrameFillMode;
        final weatherEnabled = settings.photoFrameWeatherEnabled;
        return _TabBody(
          title: 'Screensaver',
          subtitle: 'Photo frame timing, transitions and framing',
          children: [
            const DialCaption('Photo duration'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final seconds in photoFrameIntervalPresets)
                  _ChoicePill(
                    key: Key('photo-interval-$seconds'),
                    label: _durationLabel(seconds),
                    selected: interval == seconds,
                    onTap: () => settings.setPhotoFrameIntervalSeconds(seconds),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            const DialCaption('Transition'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final style in PhotoFrameTransition.values)
                  _ChoicePill(
                    key: Key('photo-transition-${style.storageKey}'),
                    label: style.label,
                    selected: transition == style.storageKey,
                    onTap: () =>
                        settings.setPhotoFrameTransition(style.storageKey),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              PhotoFrameTransition.fromStorageKey(transition).shortDescription,
              key: const Key('photo-transition-description'),
              style: TextStyle(
                color: DialThemeScope.of(context).muted,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const DialCaption('Order'),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          _ChoicePill(
                            key: const Key('photo-order-shuffle'),
                            label: 'Shuffle',
                            selected: shuffle,
                            onTap: () => settings.setPhotoFrameShuffle(true),
                          ),
                          _ChoicePill(
                            key: const Key('photo-order-sequential'),
                            label: 'In order',
                            selected: !shuffle,
                            onTap: () => settings.setPhotoFrameShuffle(false),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const DialCaption('Framing'),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          _ChoicePill(
                            key: const Key('photo-fill-fill'),
                            label: 'Fill frame',
                            selected: fillMode == 'fill',
                            onTap: () => settings.setPhotoFrameFillMode('fill'),
                          ),
                          _ChoicePill(
                            key: const Key('photo-fill-fit'),
                            label: 'Fit photo',
                            selected: fillMode == 'fit',
                            onTap: () => settings.setPhotoFrameFillMode('fit'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            DialSettingRow(
              title: 'Enable weather',
              subtitle: 'Alternates every other screen with Google Photos, or stays on weather when no photos are active',
              trailing: DialSwitch(
                key: const Key('photo-weather-enabled'),
                value: weatherEnabled,
                onChanged: settings.setPhotoFrameWeatherEnabled,
              ),
            ),
          ],
        );
      },
    );
  }

  static String _durationLabel(int seconds) =>
      seconds >= 60 ? '${seconds ~/ 60}m' : '${seconds}s';
}

class _ChoicePill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ChoicePill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 72, minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? theme.accent.withValues(alpha: 0.16) : theme.soft,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: selected ? theme.accent : theme.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected) ...[
                Icon(LucideIcons.check, size: 16, color: theme.accent),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FinishSwatch extends StatelessWidget {
  final DialFinish finish;
  final bool selected;
  final VoidCallback onTap;

  const _FinishSwatch({
    required this.finish,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final preview = DialTheme.of(finish);
    return InkWell(
      key: Key('appearance-finish-${finish.wireName}'),
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        width: 140,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? theme.accent : theme.border,
            width: selected ? 2.5 : 1,
          ),
        ),
        child: Column(
          children: [
            Container(
              height: 74,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: preview.backdrop,
                ),
              ),
              alignment: Alignment.center,
              child: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: SweepGradient(
                    colors: [...preview.arc, preview.arc.first],
                  ),
                  border: Border.all(color: preview.edge, width: 2),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (selected) ...[
                  Icon(LucideIcons.check, size: 16, color: theme.accent),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    finish.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.foreground,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _WeatherTab extends StatelessWidget {
  final WeatherService? service;

  const _WeatherTab({required this.service});

  @override
  Widget build(BuildContext context) {
    final weather = service;
    if (weather == null) {
      return const _TabBody(
        title: 'Weather',
        subtitle: 'Weather is not available on this device.',
        children: [],
      );
    }
    return ListenableBuilder(
      listenable: weather,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(child: DialSectionTitle('Weather')),
              WeatherUnitToggle(service: weather),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(child: WeatherLocationSearch(service: weather)),
        ],
      ),
    );
  }
}

class _DevicesTab extends StatelessWidget {
  final SettingsPanel panel;

  const _DevicesTab({required this.panel});

  @override
  Widget build(BuildContext context) {
    final connected = panel.machineName != null;
    final weight = panel.scaleWeight;
    return _TabBody(
      title: 'Devices',
      children: [
        DialSettingRow(
          title: panel.machineName ?? 'Espresso machine',
          subtitle: panel.readiness.label,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DialPillButton(
                key: const Key('devices-wake'),
                label: 'Wake',
                icon: LucideIcons.power,
                height: 42,
                fontSize: 15,
                onPressed: connected ? panel.onWakeMachine : null,
              ),
              const SizedBox(width: 8),
              DialPillButton(
                key: const Key('devices-sleep'),
                label: 'Sleep',
                icon: LucideIcons.moon,
                height: 42,
                fontSize: 15,
                onPressed: connected ? panel.onSleepMachine : null,
              ),
            ],
          ),
        ),
        DialSettingRow(
          title: 'Bluetooth scale',
          subtitle: panel.scaleConnected
              ? 'Connected${weight == null ? '' : ' · ${weight.toStringAsFixed(1)} g'} · Auto-stop on'
              : 'Disconnected · Timed stop only',
          trailing: Icon(
            panel.scaleConnected
                ? LucideIcons.bluetoothConnected
                : LucideIcons.bluetooth,
            color: DialThemeScope.of(context).muted,
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            DialPillButton(
              key: const Key('devices-scan'),
              label: 'Scan and connect',
              icon: LucideIcons.refreshCw,
              onPressed: () => panel.onOpenRoute(LauncherScanPage.routeName),
            ),
            DialPillButton(
              key: const Key('devices-manage'),
              label: 'Device management',
              icon: LucideIcons.slidersHorizontal,
              onPressed: () =>
                  panel.onOpenRoute(DeviceManagementPage.routeName),
            ),
          ],
        ),
      ],
    );
  }
}

class _AiAgentsTab extends StatefulWidget {
  final SettingsController settings;
  final McpServerService? server;

  const _AiAgentsTab({required this.settings, required this.server});

  @override
  State<_AiAgentsTab> createState() => _AiAgentsTabState();
}

class _AiAgentsTabState extends State<_AiAgentsTab> {
  bool _revealToken = false;

  SettingsController get settings => widget.settings;

  @override
  Widget build(BuildContext context) {
    final mcp = widget.server;
    if (mcp == null) {
      return _content(context, null);
    }
    return ListenableBuilder(
      listenable: mcp,
      builder: (context, _) => _content(context, mcp),
    );
  }

  Widget _content(BuildContext context, McpServerService? mcp) {
    final theme = DialThemeScope.of(context);
    final running = mcp?.isRunning ?? false;
    final port = mcp?.boundPort ?? settings.mcpServerPort;
    final activity = mcp?.recentActivity ?? const <McpActivityEntry>[];
    final tools = mcp?.tools ?? const <McpToolDefinition>[];
    return _TabBody(
      title: 'AI Agents',
      subtitle: 'Local MCP server for agents on your network',
      children: [
        DialSettingRow(
          title: 'Local MCP server',
          subtitle: running
              ? 'Listening on port :$port'
              : (settings.mcpServerEnabled
                    ? 'Starting on port :$port'
                    : 'Offline · port :$port'),
          trailing: DialSwitch(
            key: const Key('mcp-enabled'),
            value: settings.mcpServerEnabled,
            onChanged: settings.setMcpServerEnabled,
          ),
        ),
        if (mcp?.authToken case final token?) ..._tokenSection(mcp!, token),
        const SizedBox(height: 14),
        DialCaption('Tools · ${tools.length}'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final tool in tools)
              Tooltip(
                message: tool.description,
                child: Chip(
                  label: Text(tool.name),
                  backgroundColor: theme.soft,
                  side: BorderSide(color: theme.border),
                  labelStyle: TextStyle(color: theme.foreground, fontSize: 13),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Expanded(child: DialCaption('Recent activity')),
            DialPillButton(
              key: const Key('mcp-clear'),
              label: 'Clear log',
              height: 40,
              fontSize: 14,
              onPressed: activity.isEmpty ? null : mcp?.clearActivity,
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (activity.isEmpty)
          Text(
            'No agent activity yet.',
            style: TextStyle(color: theme.muted, fontSize: 15),
          ),
        for (final entry in activity.take(20))
          DialSettingRow(
            key: Key(
              'mcp-activity-${entry.toolName}-${entry.timestamp.microsecondsSinceEpoch}',
            ),
            title: entry.summary,
            subtitle:
                '${entry.toolName} · ${entry.durationMs} ms${entry.ok ? '' : ' · failed'}',
            trailing: Text(
              formatClockWithMeridiem(
                entry.timestamp,
                use24Hour: use24HourClock(context),
              ),
              style: TextStyle(color: theme.muted, fontSize: 14),
            ),
          ),
      ],
    );
  }

  List<Widget> _tokenSection(McpServerService mcp, String token) {
    final theme = DialThemeScope.of(context);
    final shown = _revealToken ? token : maskMcpAuthToken(token);
    return [
      const SizedBox(height: 10),
      DialSettingRow(
        title: 'Bearer token',
        subtitle: shown,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DialPillButton(
              key: const Key('mcp-token-reveal'),
              label: _revealToken ? 'Hide' : 'Reveal',
              icon: _revealToken ? LucideIcons.eyeOff : LucideIcons.eye,
              height: 40,
              fontSize: 14,
              onPressed: () => setState(() => _revealToken = !_revealToken),
            ),
            const SizedBox(width: 8),
            DialPillButton(
              key: const Key('mcp-token-copy'),
              label: 'Copy',
              icon: LucideIcons.copy,
              height: 40,
              fontSize: 14,
              onPressed: () => _copyToken(token),
            ),
            if (mcp.canRegenerateAuthToken) ...[
              const SizedBox(width: 8),
              DialPillButton(
                key: const Key('mcp-token-regenerate'),
                label: 'New token',
                icon: LucideIcons.refreshCw,
                height: 40,
                fontSize: 14,
                onPressed: () => _regenerate(mcp),
              ),
            ],
          ],
        ),
      ),
      Text(
        'Agents must send the header  Authorization: Bearer $shown',
        key: const Key('mcp-token-usage'),
        style: TextStyle(color: theme.muted, fontSize: 14),
      ),
    ];
  }

  Future<void> _copyToken(String token) async {
    await Clipboard.setData(ClipboardData(text: token));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(const SnackBar(content: Text('Bearer token copied')));
  }

  Future<void> _regenerate(McpServerService mcp) async {
    try {
      await mcp.regenerateAuthToken();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

String maskMcpAuthToken(String token) {
  if (token.length <= 8) return '•' * token.length;
  return '${token.substring(0, 4)}${'•' * 12}${token.substring(token.length - 4)}';
}

class _SystemTab extends StatelessWidget {
  final SettingsController settings;
  final ValueChanged<String> onOpenRoute;

  const _SystemTab({required this.settings, required this.onOpenRoute});

  @override
  Widget build(BuildContext context) {
    return _TabBody(
      title: 'System',
      children: [
        DialSettingRow(
          title: 'Bare-Metal Lean Mode',
          subtitle:
              'Skip the skin web server, API docs and idle plugins on boot. '
              'Changes take effect on next app restart.',
          trailing: DialSwitch(
            key: const Key('system-lean-mode'),
            value: settings.leanModeEnabled,
            onChanged: settings.setLeanModeEnabled,
          ),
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
