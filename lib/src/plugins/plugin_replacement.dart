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
  });

  final PluginManifest installed;
  final PluginManifest candidate;

  final List<String> addedPermissions;
  final bool codeChanged;
  final bool sourceChanged;
  final bool holdsSecureSettings;

  bool get handsOverSecureSettings =>
      holdsSecureSettings && (codeChanged || sourceChanged);

  bool get needsReview =>
      addedPermissions.isNotEmpty || handsOverSecureSettings;

  PluginReplacement holdingSecureSettings() => PluginReplacement(
    installed: installed,
    candidate: candidate,
    addedPermissions: addedPermissions,
    codeChanged: codeChanged,
    sourceChanged: sourceChanged,
    holdsSecureSettings: true,
  );
}

final class PluginReplacementDecision {
  const PluginReplacementDecision({
    this.approvedPermissions = const {},
    this.keepSecureSettings,
  });

  final Set<String> approvedPermissions;
  final bool? keepSecureSettings;

  bool approves(PluginReplacement replacement) =>
      replacement.addedPermissions.every(approvedPermissions.contains) &&
      (!replacement.handsOverSecureSettings || keepSecureSettings != null);
}

typedef PluginReplacementApprover =
    FutureOr<PluginReplacementDecision?> Function(
      PluginReplacement replacement,
    );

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
      if (replacement.handsOverSecureSettings)
        'gives new code its stored passwords and tokens, so approval has to '
            'choose whether to keep or clear them',
    ];
    return 'Replacing ${replacement.candidate.id} ${reasons.join(' and ')}';
  }

  @override
  String toString() => message;
}

const pluginDriverGrantPrefix = 'driver:';

List<String> addedPluginPermissions(
  PluginManifest installed,
  PluginManifest candidate,
) {
  final installedDrivers = {
    for (final driver in installed.drivers) driver.id: _driverGrant(driver),
  };
  return [
    ...candidate.permissions
        .difference(installed.permissions)
        .map((permission) => permission.wireName),
    for (final driver in candidate.drivers)
      if (installedDrivers[driver.id] != _driverGrant(driver))
        '$pluginDriverGrantPrefix${driver.id}',
  ]..sort();
}

String _driverGrant(PluginDriverDeclaration driver) =>
    jsonEncode([driver.type.name, driver.ble?.toJson()]);
