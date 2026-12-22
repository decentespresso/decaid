import 'package:reaprime/src/plugins/plugin_version.dart';

const pluginSourceMetadataFileName = '.rea_source.json';

/// GitHub repositories the bundled plugins are published from. A bundled copy
/// is the app-owned floor; this table lets an installed copy keep receiving
/// releases from its canonical repo.
const bundledPluginRepos = <String, String>{
  'dye2.reaplugin': 'decentespresso/dye2',
  'shot-upload.reaplugin': 'decentespresso/shot-upload',
  'dcamp.reaplugin': 'decentespresso/decaid-dcamp-plugin',
  'auto-flow-cal.reaplugin': 'decentespresso/decaid-de1-autocal-plugin',
};

enum PluginSourceKind {
  githubRelease('github_release'),
  githubBranch('github_branch'),
  localZip('local_zip'),
  localFolder('local_folder'),
  localSource('local_source');

  final String wireName;

  const PluginSourceKind(this.wireName);

  static PluginSourceKind? fromWireName(String? value) {
    for (final kind in PluginSourceKind.values) {
      if (kind.wireName == value) return kind;
    }
    return null;
  }

  bool get isManaged =>
      this == PluginSourceKind.githubRelease ||
      this == PluginSourceKind.githubBranch;
}

class PluginPendingUpdate {
  final String version;
  final String? releaseTag;
  final String? commit;
  final String? assetName;
  final int? assetId;
  final String? assetDigest;
  final DateTime? assetUpdatedAt;
  final String? stagedDigest;
  final List<String> addedPermissions;
  final bool handsOverSecureSettings;
  final DateTime detectedAt;

  const PluginPendingUpdate({
    required this.version,
    this.releaseTag,
    this.commit,
    this.assetName,
    this.assetId,
    this.assetDigest,
    this.assetUpdatedAt,
    this.stagedDigest,
    required this.addedPermissions,
    this.handsOverSecureSettings = false,
    required this.detectedAt,
  });

  factory PluginPendingUpdate.fromJson(Map<String, dynamic> json) {
    return PluginPendingUpdate(
      version: json['version'] as String,
      releaseTag: json['releaseTag'] as String?,
      commit: json['commit'] as String?,
      assetName: json['assetName'] as String?,
      assetId: json['assetId'] as int?,
      assetDigest: json['assetDigest'] as String?,
      assetUpdatedAt: json['assetUpdatedAt'] != null
          ? DateTime.parse(json['assetUpdatedAt'] as String)
          : null,
      stagedDigest: json['stagedDigest'] as String?,
      addedPermissions: ((json['addedPermissions'] as List?) ?? [])
          .cast<String>(),
      handsOverSecureSettings:
          json['handsOverSecureSettings'] as bool? ?? false,
      detectedAt: DateTime.parse(json['detectedAt'] as String),
    );
  }

  bool sameReviewAs(PluginPendingUpdate other) =>
      version == other.version &&
      releaseTag == other.releaseTag &&
      commit == other.commit &&
      assetName == other.assetName &&
      assetId == other.assetId &&
      assetDigest == other.assetDigest &&
      assetUpdatedAt == other.assetUpdatedAt &&
      stagedDigest == other.stagedDigest &&
      handsOverSecureSettings == other.handsOverSecureSettings &&
      addedPermissions.length == other.addedPermissions.length &&
      addedPermissions.every(other.addedPermissions.contains);

  bool get bindsCandidate =>
      stagedDigest != null ||
      assetName != null ||
      assetId != null ||
      assetDigest != null ||
      assetUpdatedAt != null;

  Map<String, dynamic> toJson() => {
    'version': version,
    'releaseTag': releaseTag,
    'commit': commit,
    'assetName': assetName,
    'assetId': assetId,
    'assetDigest': assetDigest,
    'assetUpdatedAt': assetUpdatedAt?.toIso8601String(),
    'stagedDigest': stagedDigest,
    'addedPermissions': addedPermissions,
    'handsOverSecureSettings': handsOverSecureSettings,
    'detectedAt': detectedAt.toIso8601String(),
  };
}

/// The latest update candidate Decaid refused because it needs a newer host.
/// Kept apart from the installed release tag or commit so suppressing a
/// repeated check never rewrites what is installed.
class PluginIncompatibleUpdate {
  final String pluginId;
  final String? version;
  final String? releaseTag;
  final String? commit;
  final String? assetName;
  final int? assetId;
  final String? assetDigest;
  final DateTime? assetUpdatedAt;
  final String minDecaidVersion;
  final String hostVersion;
  final DateTime detectedAt;

  const PluginIncompatibleUpdate({
    required this.pluginId,
    this.version,
    this.releaseTag,
    this.commit,
    this.assetName,
    this.assetId,
    this.assetDigest,
    this.assetUpdatedAt,
    required this.minDecaidVersion,
    required this.hostVersion,
    required this.detectedAt,
  });

  factory PluginIncompatibleUpdate.fromJson(Map<String, dynamic> json) {
    final pluginId = json['pluginId'];
    if (pluginId is! String || pluginId.isEmpty) {
      throw const FormatException('Plugin id must be a string');
    }
    final minDecaidVersion = json['minDecaidVersion'];
    if (minDecaidVersion is! String) {
      throw const FormatException(
        'Plugin minDecaidVersion must be a SemVer string',
      );
    }
    parsePluginSemVer(minDecaidVersion);
    final hostVersion = json['hostVersion'];
    if (hostVersion is! String) {
      throw const FormatException('Plugin hostVersion must be a string');
    }
    final detectedAt = json['detectedAt'];
    if (detectedAt is! String) {
      throw const FormatException('Plugin detection time must be a string');
    }
    return PluginIncompatibleUpdate(
      pluginId: pluginId,
      version: _optionalString(json['version'], 'version'),
      releaseTag: _optionalString(json['releaseTag'], 'releaseTag'),
      commit: _optionalString(json['commit'], 'commit'),
      assetName: _optionalString(json['assetName'], 'assetName'),
      assetId: _optionalInt(json['assetId'], 'assetId'),
      assetDigest: _optionalString(json['assetDigest'], 'assetDigest'),
      assetUpdatedAt: _optionalDateTime(
        json['assetUpdatedAt'],
        'assetUpdatedAt',
      ),
      minDecaidVersion: minDecaidVersion,
      hostVersion: hostVersion,
      detectedAt: DateTime.parse(detectedAt),
    );
  }

  Map<String, dynamic> toJson() => {
    'pluginId': pluginId,
    'version': version,
    'releaseTag': releaseTag,
    'commit': commit,
    'assetName': assetName,
    'assetId': assetId,
    'assetDigest': assetDigest,
    'assetUpdatedAt': assetUpdatedAt?.toIso8601String(),
    'minDecaidVersion': minDecaidVersion,
    'hostVersion': hostVersion,
    'detectedAt': detectedAt.toIso8601String(),
  };
}

class PluginSource {
  final PluginSourceKind kind;
  final String? repo;
  final String? branch;
  final String? commit;
  final String? releaseTag;
  final String? assetName;
  final bool includePrerelease;
  final DateTime installedAt;
  final DateTime? lastChecked;
  final String? lastError;
  final PluginPendingUpdate? pendingUpdate;
  final PluginIncompatibleUpdate? incompatibleUpdate;

  const PluginSource({
    required this.kind,
    this.repo,
    this.branch,
    this.commit,
    this.releaseTag,
    this.assetName,
    this.includePrerelease = false,
    required this.installedAt,
    this.lastChecked,
    this.lastError,
    this.pendingUpdate,
    this.incompatibleUpdate,
  });

  factory PluginSource.fromJson(Map<String, dynamic> json) {
    final kind = PluginSourceKind.fromWireName(json['kind'] as String?);
    if (kind == null) {
      throw FormatException('Unknown plugin source kind: ${json['kind']}');
    }
    return PluginSource(
      kind: kind,
      repo: json['repo'] as String?,
      branch: json['branch'] as String?,
      commit: json['commit'] as String?,
      releaseTag: json['releaseTag'] as String?,
      assetName: json['assetName'] as String?,
      includePrerelease: json['includePrerelease'] as bool? ?? false,
      installedAt: DateTime.parse(json['installedAt'] as String),
      lastChecked: json['lastChecked'] != null
          ? DateTime.parse(json['lastChecked'] as String)
          : null,
      lastError: json['lastError'] as String?,
      pendingUpdate: json['pendingUpdate'] != null
          ? PluginPendingUpdate.fromJson(
              json['pendingUpdate'] as Map<String, dynamic>,
            )
          : null,
      incompatibleUpdate: _readIncompatibleUpdate(json['incompatibleUpdate']),
    );
  }

  /// Who the code comes from: the install kind, the repository and, for a
  /// branch install, the branch. Updates keep it; moving to another
  /// repository, branch or kind changes it. Null when no repository is named.
  String? get origin {
    final repo = this.repo;
    if (!kind.isManaged || repo == null) return null;
    final branch = kind == PluginSourceKind.githubBranch
        ? ':${this.branch ?? 'main'}'
        : '';
    return '${kind.wireName}:${repo.toLowerCase()}$branch';
  }

  /// Whether installing from [candidate] over code recorded as [this] changes
  /// where the code comes from. Code of unknown origin always does.
  bool changedBy(PluginSource candidate) {
    final installed = origin;
    return installed == null || installed != candidate.origin;
  }

  /// Whether [other] records the same install as this one, ignoring what
  /// update checks add to it (last check, last error, pending update).
  bool sameInstallAs(PluginSource other) =>
      kind == other.kind &&
      origin == other.origin &&
      commit == other.commit &&
      releaseTag == other.releaseTag &&
      assetName == other.assetName &&
      includePrerelease == other.includePrerelease &&
      installedAt == other.installedAt;

  Map<String, dynamic> toJson() => {
    'kind': kind.wireName,
    'repo': repo,
    'branch': branch,
    'commit': commit,
    'releaseTag': releaseTag,
    'assetName': assetName,
    'includePrerelease': includePrerelease,
    'installedAt': installedAt.toIso8601String(),
    'lastChecked': lastChecked?.toIso8601String(),
    'lastError': lastError,
    'pendingUpdate': pendingUpdate?.toJson(),
    'incompatibleUpdate': incompatibleUpdate?.toJson(),
  };

  PluginSource copyWith({
    String? repo,
    String? commit,
    String? releaseTag,
    DateTime? lastChecked,
    String? lastError,
    PluginPendingUpdate? pendingUpdate,
    PluginIncompatibleUpdate? incompatibleUpdate,
    bool clearLastError = false,
    bool clearPendingUpdate = false,
    bool clearIncompatibleUpdate = false,
  }) {
    return PluginSource(
      kind: kind,
      repo: repo ?? this.repo,
      branch: branch,
      commit: commit ?? this.commit,
      releaseTag: releaseTag ?? this.releaseTag,
      assetName: assetName,
      includePrerelease: includePrerelease,
      installedAt: installedAt,
      lastChecked: lastChecked ?? this.lastChecked,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      pendingUpdate: clearPendingUpdate
          ? null
          : (pendingUpdate ?? this.pendingUpdate),
      incompatibleUpdate: clearIncompatibleUpdate
          ? null
          : (incompatibleUpdate ?? this.incompatibleUpdate),
    );
  }
}

PluginIncompatibleUpdate? _readIncompatibleUpdate(Object? raw) {
  if (raw is! Map) return null;
  try {
    return PluginIncompatibleUpdate.fromJson(Map<String, dynamic>.from(raw));
  } catch (_) {
    return null;
  }
}

String? _optionalString(Object? value, String field) {
  if (value == null || value is String) return value as String?;
  throw FormatException('Plugin $field must be a string');
}

int? _optionalInt(Object? value, String field) {
  if (value == null || value is int) return value as int?;
  throw FormatException('Plugin $field must be an integer');
}

DateTime? _optionalDateTime(Object? value, String field) {
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('Plugin $field must be a date string');
  }
  return DateTime.parse(value);
}
