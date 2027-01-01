import 'package:collection/collection.dart';

import '../notifications/native_notification.dart';
import 'plugin_device_surface_authority.dart';
import 'plugin_manifest.dart';

/// Whether [id] is reserved for notices the host posts under a plugin's name,
/// such as the machine-control prompt, which the plugin must not reword or
/// dismiss.
bool isHostNoticeId(String id) => id.toLowerCase().startsWith('host.');

typedef PluginDeviceSurfaceAuthorityLookup =
    PluginDeviceSurfaceAuthority? Function(String deviceId);
typedef PluginDeviceRegistrationLookup = String? Function(String deviceId);

NativeNotification parsePluginNotification({
  required String pluginId,
  required String pluginName,
  required dynamic payload,
  required bool canOpenAccount,
  PluginManifest? manifest,
  PluginDeviceSurfaceAuthorityLookup? activeDeviceAuthority,
  PluginDeviceRegistrationLookup? activeDeviceRegistrationId,
}) {
  if (payload is! Map) throw const FormatException('Invalid notification');
  final rawAction = payload['action'];
  final NotificationAction? action;
  if (rawAction == null) {
    action = null;
  } else {
    if (rawAction is! Map) {
      throw const FormatException('Invalid notification action');
    }
    final type = rawAction['type'];
    if (type == 'openPluginSurface' && manifest != null) {
      final resolved = _resolvePluginSurfaceAction(
        manifest,
        rawAction,
        activeDeviceAuthority: activeDeviceAuthority,
        activeDeviceRegistrationId: activeDeviceRegistrationId,
      );
      action = NotificationAction(
        id: notificationText(rawAction['id'], 128),
        label: notificationText(rawAction['label'], 40),
        type: NotificationActionType.openPluginSurface,
        href: resolved.href,
        deviceRegistrationId: resolved.deviceRegistrationId,
      );
    } else if (type != 'openExternalUrl' &&
        !(type == 'openDecentAccount' && canOpenAccount)) {
      throw const FormatException('Notification action is not permitted');
    } else {
      action = NotificationAction.fromJson(
        Map<String, dynamic>.from(rawAction),
      );
    }
  }
  final id = notificationText(payload['id'], 128);
  if (isHostNoticeId(id)) {
    throw const FormatException(
      'Notification ids starting with host. are reserved',
    );
  }
  return NativeNotification(
    namespace: NotificationNamespace.plugin,
    sourceId: notificationText(pluginId, 128),
    sourceName: notificationText(pluginName, 256),
    id: id,
    message: notificationText(payload['message'], 600),
    actions: action == null ? const [] : [action],
  );
}

String _checkedPluginSurfaceHref(String href) {
  if (!isPluginSurfaceHref(href)) {
    throw const FormatException('Invalid plugin surface action');
  }
  return href;
}

String resolvePluginSurfaceAction(
  PluginManifest manifest,
  Map action, {
  PluginDeviceSurfaceAuthorityLookup? activeDeviceAuthority,
}) => _resolvePluginSurfaceAction(
  manifest,
  action,
  activeDeviceAuthority: activeDeviceAuthority,
).href;

({String href, String? deviceRegistrationId}) _resolvePluginSurfaceAction(
  PluginManifest manifest,
  Map action, {
  PluginDeviceSurfaceAuthorityLookup? activeDeviceAuthority,
  PluginDeviceRegistrationLookup? activeDeviceRegistrationId,
}) {
  const allowedKeys = {
    'id',
    'label',
    'type',
    'pluginId',
    'surface',
    'surfaceId',
    'endpoint',
    'deviceId',
  };
  final hasSurfaceAlias = action.containsKey('surface');
  final hasSurfaceId = action.containsKey('surfaceId');
  final surfaceId = hasSurfaceAlias ? action['surface'] : action['surfaceId'];
  final endpoint = action['endpoint'];
  final deviceId = action['deviceId'];
  if (action.keys.any((key) => !allowedKeys.contains(key)) ||
      (action.containsKey('pluginId') && action['pluginId'] != manifest.id) ||
      (hasSurfaceAlias && hasSurfaceId) ||
      (surfaceId == null) == (endpoint == null) ||
      (surfaceId != null && surfaceId is! String) ||
      (endpoint != null && endpoint is! String)) {
    throw const FormatException('Invalid plugin surface action');
  }
  bool matches(PluginDeviceSurface surface) => surfaceId != null
      ? surface.id == surfaceId
      : surface.endpoint == endpoint;
  if (deviceId == null) {
    final surfaces = manifest.surfaces.where(matches).toList();
    if (surfaces.length != 1) {
      throw const FormatException('Undeclared plugin surface');
    }
    return (
      href: _checkedPluginSurfaceHref(
        pluginSurfaceHref(manifest.id, surfaces.single),
      ),
      deviceRegistrationId: null,
    );
  }
  final targetDeviceId = notificationText(deviceId, 256);
  final authority = activeDeviceAuthority?.call(targetDeviceId);
  if (authority == null || authority.pluginId != manifest.id) {
    throw const FormatException('Undeclared plugin device surface');
  }
  final surfaces = authority.declaredSurfaces.where(matches).toList();
  if (surfaces.length != 1) {
    throw const FormatException('Undeclared plugin device surface');
  }
  final resolved = authority.resolve(
    targetDeviceId,
    available: [surfaces.single.id],
  );
  if (resolved.length != 1) {
    throw const FormatException('Undeclared plugin device surface');
  }
  final registrationId = activeDeviceRegistrationId?.call(targetDeviceId);
  if (activeDeviceRegistrationId != null && registrationId == null) {
    throw const FormatException('Undeclared plugin device surface');
  }
  return (
    href: _checkedPluginSurfaceHref(resolved.single['href']!),
    deviceRegistrationId: registrationId,
  );
}

String? pluginSetupReason(
  PluginManifest manifest,
  Iterable<NativeNotification> notices,
) {
  final setup = manifest.surfaces.firstWhereOrNull(
    (surface) => surface.role == 'setup',
  );
  if (setup == null) return null;
  final href = pluginSurfaceHref(manifest.id, setup);
  return notices
      .firstWhereOrNull(
        (notice) =>
            notice.namespace == NotificationNamespace.plugin &&
            notice.sourceId == manifest.id &&
            notice.actions.any(
              (action) =>
                  action.type == NotificationActionType.openPluginSurface &&
                  action.href == href,
            ),
      )
      ?.message;
}
