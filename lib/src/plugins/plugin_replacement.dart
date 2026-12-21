import 'dart:async';
import 'dart:convert';

import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';

final class PluginReplacement {
  const PluginReplacement({
    required this.installed,
    required this.candidate,
    required this.addedPermissions,
    required this.codeChanged,
    required this.sourceChanged,
    required this.holdsSecureSettings,
    this.dropsSecureSettings = false,
    this.requiresSettingsReset = false,
  });

  final PluginManifest installed;
  final PluginManifest candidate;

  final List<String> addedPermissions;
  final bool codeChanged;
  final bool sourceChanged;
  final bool holdsSecureSettings;

  /// The candidate manifest no longer declares, as a secure setting of the
  /// same type, a secret the installed plugin holds, so loading it would
  /// delete that secret.
  final bool dropsSecureSettings;
  final bool requiresSettingsReset;

  /// Stored secure settings that only an explicit keep/clear choice may hand
  /// to the candidate or delete.
  bool get handsOverSecureSettings =>
      holdsSecureSettings &&
      (codeChanged || sourceChanged || dropsSecureSettings);

  bool get needsReview =>
      requiresSettingsReset ||
      addedPermissions.isNotEmpty ||
      handsOverSecureSettings;

  PluginReplacement holdingSecureSettings({bool? drops}) => PluginReplacement(
    installed: installed,
    candidate: candidate,
    addedPermissions: addedPermissions,
    codeChanged: codeChanged,
    sourceChanged: sourceChanged,
    holdsSecureSettings: true,
    dropsSecureSettings: drops ?? dropsSecureSettings,
    requiresSettingsReset: requiresSettingsReset,
  );
}

final class PluginReplacementDecision {
  const PluginReplacementDecision({
    this.approvedPermissions = const {},
    this.keepSecureSettings,
    this.clearAllSettings = false,
    this.onSecureSettingsCleared,
  });

  final Set<String> approvedPermissions;
  final bool? keepSecureSettings;
  final bool clearAllSettings;

  /// Called when the replacement this decision approved deleted stored
  /// secure settings.
  final void Function(List<String>)? onSecureSettingsCleared;

  bool approves(PluginReplacement replacement) =>
      replacement.addedPermissions.every(approvedPermissions.contains) &&
      (replacement.requiresSettingsReset
          ? clearAllSettings && keepSecureSettings != true
          : !replacement.handsOverSecureSettings || keepSecureSettings != null);
}

typedef PluginReplacementApprover =
    FutureOr<PluginReplacementDecision?> Function(
      PluginReplacement replacement,
    );

final class PluginManualRecoveryRequiredException
    implements UserFacingException {
  const PluginManualRecoveryRequiredException();

  @override
  String get message =>
      'Managed updates cannot reset settings. Repair the installed manifest or reinstall manually from Plugins and explicitly choose to clear all settings.';
}

class PluginReplacementApprovalRequiredException
    implements UserFacingException {
  PluginReplacementApprovalRequiredException(this.replacement);

  final PluginReplacement replacement;

  @override
  String get message {
    final added = replacement.addedPermissions;
    final reasons = [
      if (added.isNotEmpty)
        'adds permissions that need approval: ${added.join(', ')}',
      if (replacement.requiresSettingsReset)
        'requires a readable installed manifest or explicit approval to clear all settings (clearAllSettings: true)'
      else if (replacement.handsOverSecureSettings)
        replacement.codeChanged || replacement.sourceChanged
            ? 'gives new code its stored passwords and tokens, so approval has '
                  'to choose whether to keep or clear them'
            : 'drops stored passwords or tokens from its manifest, so approval '
                  'has to choose whether to keep or clear them',
    ];
    return 'Replacing ${replacement.candidate.id} ${reasons.join(' and ')}';
  }

  @override
  String toString() => message;
}

const pluginDriverGrantPrefix = 'driver:';

List<String> addedPluginPermissions(
  PluginManifest? installed,
  PluginManifest candidate,
) {
  final installedDrivers = {
    if (installed != null)
      for (final driver in installed.drivers) driver.id: _driverGrant(driver),
  };
  return [
    ...candidate.permissions
        .difference(installed?.permissions ?? const <PluginPermissions>{})
        .map((permission) => permission.wireName),
    for (final driver in candidate.drivers)
      if (installedDrivers[driver.id] != _driverGrant(driver))
        '$pluginDriverGrantPrefix${driver.id}',
  ]..sort();
}

String _driverGrant(PluginDriverDeclaration driver) =>
    jsonEncode([driver.type.name, driver.ble?.toJson()]);
