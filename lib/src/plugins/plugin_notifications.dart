import '../notifications/native_notification.dart';

/// Whether [id] is reserved for notices the host posts under a plugin's name,
/// such as the machine-control prompt, which the plugin must not reword or
/// dismiss.
bool isHostNoticeId(String id) => id.toLowerCase().startsWith('host.');

NativeNotification parsePluginNotification({
  required String pluginId,
  required String pluginName,
  required dynamic payload,
  required bool canOpenAccount,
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
    if (type != 'openExternalUrl' &&
        !(type == 'openDecentAccount' && canOpenAccount)) {
      throw const FormatException('Notification action is not permitted');
    }
    action = NotificationAction.fromJson(Map<String, dynamic>.from(rawAction));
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
