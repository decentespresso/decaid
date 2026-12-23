import 'dart:async';

import 'package:logging/logging.dart';
import 'package:reaprime/src/services/mcp/decaid_mcp_tools.dart';
import 'package:reaprime/src/services/mcp/mcp_server_service.dart';
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_display_controller.dart';

export 'package:reaprime/src/tablet_ui/screensaver_webhook_notifier.dart';

final Logger _log = Logger('TabletServices');

Future<void> applyMcpDisplayAction(
  DecaidDisplayAction action,
  DecaidDisplayTheme? theme, {
  required TabletDisplayController display,
  required SettingsController settings,
  GooglePhotosPickerService? photos,
}) async {
  if (!display.isAttached) {
    throw const McpToolException('Display shell is not attached');
  }
  switch (action) {
    case DecaidDisplayAction.photoFrame:
      display.enterPhotoFrame();
    case DecaidDisplayAction.wake:
      display.wakeFromPhotoFrame();
    case DecaidDisplayAction.nextPhoto:
      photos?.nextPhoto();
    case DecaidDisplayAction.setTheme:
      await _applyTheme(theme, settings);
  }
}

Future<void> _applyTheme(
  DecaidDisplayTheme? theme,
  SettingsController settings,
) async {
  if (theme == null) return;
  if (theme == DecaidDisplayTheme.auto) {
    await settings.setDialAutoDayNight(true);
    return;
  }
  await settings.setDialAutoDayNight(false);
  await settings.setDialThemeFinish(theme.wireName);
}

void startTabletServicesInBackground({
  WeatherService? weather,
  GooglePhotosPickerService? photos,
}) {
  if (weather != null) {
    unawaited(
      weather.initialize().catchError((Object error, StackTrace stackTrace) {
        _log.warning('Weather service failed to start', error, stackTrace);
      }),
    );
  }
  if (photos != null) {
    unawaited(
      photos.initialize().catchError((Object error, StackTrace stackTrace) {
        _log.warning(
          'Google Photos service failed to start',
          error,
          stackTrace,
        );
      }),
    );
  }
}

class McpServerSettingsSync {
  final SettingsController settings;
  final McpServerService server;
  bool? _appliedEnabled;
  int? _appliedPort;
  Future<void> _pending = Future.value();
  bool _disposed = false;

  McpServerSettingsSync({required this.settings, required this.server}) {
    settings.addListener(apply);
  }

  Future<void> get settled => _pending;

  void apply() {
    if (_disposed) return;
    final enabled = settings.mcpServerEnabled;
    final port = settings.mcpServerPort;
    if (enabled == _appliedEnabled && port == _appliedPort) return;
    final wasEnabled = _appliedEnabled ?? false;
    _appliedEnabled = enabled;
    _appliedPort = port;
    if (!enabled && !wasEnabled) return;
    _pending = _pending
        .then((_) => enabled ? server.start(port: port) : server.stop())
        .catchError((Object error, StackTrace stackTrace) {
          _log.warning(
            'MCP server update failed (port $port)',
            error,
            stackTrace,
          );
        });
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    settings.removeListener(apply);
  }
}
