import 'package:logging/logging.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/plugins/plugin_version.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';

const localDevelopmentHostVersion = '0.0.0-dev';

String pluginIncompatibilityMessage({
  required String minDecaidVersion,
  required String hostVersion,
}) =>
    'This plugin requires Decaid $minDecaidVersion or later. '
    'You are running $hostVersion.';

final _compatibilityLog = Logger('PluginCompatibility');

class PluginHostCompatibility {
  const PluginHostCompatibility({
    required this.compatible,
    required this.hostVersion,
    this.minDecaidVersion,
    this.developmentBypass = false,
  });

  final bool compatible;
  final bool developmentBypass;
  final String? minDecaidVersion;
  final String hostVersion;

  String? get message => compatible
      ? null
      : pluginIncompatibilityMessage(
          minDecaidVersion: minDecaidVersion!,
          hostVersion: hostVersion,
        );

  String? get warning => developmentBypass
      ? 'Skipping minDecaidVersion $minDecaidVersion for unversioned local '
            'build $hostVersion.'
      : null;
}

class PluginIncompatibleException extends UserFacingFormatException {
  PluginIncompatibleException({
    this.pluginId,
    this.pluginVersion,
    required this.minDecaidVersion,
    required this.hostVersion,
  }) : super(
         pluginIncompatibilityMessage(
           minDecaidVersion: minDecaidVersion,
           hostVersion: hostVersion,
         ),
       );

  final String? pluginId;
  final String? pluginVersion;
  final String minDecaidVersion;
  final String hostVersion;

  @override
  String toString() => message.toString();
}

class PluginManifestHeader {
  const PluginManifestHeader({
    required this.id,
    required this.name,
    required this.author,
    required this.description,
    required this.version,
    required this.apiVersion,
    this.minDecaidVersion,
  });

  final String id;
  final String name;
  final String author;
  final String description;
  final String version;
  final int apiVersion;
  final String? minDecaidVersion;
}

class PluginBlockedHeader {
  const PluginBlockedHeader({
    required this.id,
    required this.name,
    required this.author,
    required this.description,
    required this.version,
    required this.apiVersion,
    required this.minDecaidVersion,
    required this.hostVersion,
    required this.message,
  });

  final String id;
  final String name;
  final String author;
  final String description;
  final String version;
  final int apiVersion;
  final String minDecaidVersion;
  final String hostVersion;
  final String message;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'author': author,
    'description': description,
    'version': version,
    'apiVersion': apiVersion,
    'minDecaidVersion': minDecaidVersion,
    'hostVersion': hostVersion,
    'message': message,
  };
}

class PluginBlockedBundleUpdate {
  const PluginBlockedBundleUpdate({
    required this.pluginId,
    required this.installedVersion,
    required this.bundledVersion,
    required this.minDecaidVersion,
    required this.hostVersion,
    required this.message,
  });

  final String pluginId;
  final String? installedVersion;
  final String bundledVersion;
  final String minDecaidVersion;
  final String hostVersion;
  final String message;

  Map<String, dynamic> toJson() => {
    'pluginId': pluginId,
    'installedVersion': installedVersion,
    'bundledVersion': bundledVersion,
    'minDecaidVersion': minDecaidVersion,
    'hostVersion': hostVersion,
    'message': message,
  };
}

String? readPluginMinDecaidVersion(Map<String, dynamic> manifestJson) {
  if (!manifestJson.containsKey('minDecaidVersion')) return null;
  final raw = manifestJson['minDecaidVersion'];
  if (raw is! String) {
    throw const FormatException(
      'Plugin minDecaidVersion must be a SemVer string',
    );
  }
  parsePluginSemVer(raw);
  return raw;
}

PluginManifestHeader readPluginManifestHeader(
  Map<String, dynamic> manifestJson,
) {
  final id = manifestJson['id'];
  if (id is! String) {
    throw const FormatException('Plugin id must be a string');
  }
  final version = manifestJson['version'];
  if (version is! String) {
    throw const FormatException('Plugin version must be a string');
  }
  final apiVersion = manifestJson['apiVersion'];
  if (apiVersion is! int) {
    throw const FormatException('Plugin apiVersion must be an integer');
  }
  final name = manifestJson['name'];
  final author = manifestJson['author'];
  final description = manifestJson['description'];
  return PluginManifestHeader(
    id: id,
    name: name is String && name.isNotEmpty ? name : id,
    author: author is String ? author : '',
    description: description is String ? description : '',
    version: version,
    apiVersion: apiVersion,
    minDecaidVersion: readPluginMinDecaidVersion(manifestJson),
  );
}

PluginHostCompatibility evaluatePluginManifestCompatibility(
  Map<String, dynamic> manifestJson, {
  String hostVersion = BuildInfo.version,
  String? pluginId,
}) {
  return evaluatePluginCompatibility(
    minDecaidVersion: readPluginMinDecaidVersion(manifestJson),
    hostVersion: hostVersion,
    pluginId: pluginId,
  );
}

PluginHostCompatibility evaluatePluginCompatibility({
  String? minDecaidVersion,
  String hostVersion = BuildInfo.version,
  String? pluginId,
}) {
  if (minDecaidVersion == null) {
    return PluginHostCompatibility(compatible: true, hostVersion: hostVersion);
  }

  final minimum = parsePluginSemVer(minDecaidVersion);
  if (hostVersion == localDevelopmentHostVersion) {
    _compatibilityLog.warning(
      'Unversioned local Decaid build $hostVersion skips '
      'minDecaidVersion $minDecaidVersion'
      '${pluginId == null ? '' : ' for $pluginId'}',
    );
    return PluginHostCompatibility(
      compatible: true,
      developmentBypass: true,
      hostVersion: hostVersion,
      minDecaidVersion: minDecaidVersion,
    );
  }

  final Version host;
  try {
    host = parsePluginSemVer(hostVersion);
  } on FormatException {
    throw FormatException('Invalid Decaid version "$hostVersion"');
  }
  return PluginHostCompatibility(
    compatible: _hostSatisfies(host, minimum),
    hostVersion: hostVersion,
    minDecaidVersion: minDecaidVersion,
  );
}

bool _hostSatisfies(Version host, Version minimum) {
  if (!host.isPreRelease) return host.compareTo(minimum) >= 0;
  if (minimum.isPreRelease) return host.compareTo(minimum) >= 0;
  final first = host.preRelease.first;
  if (first is String && (first == 'beta' || first == 'rc')) {
    final hostCore = Version(host.major, host.minor, host.patch);
    final minimumCore = Version(minimum.major, minimum.minor, minimum.patch);
    return hostCore.compareTo(minimumCore) >= 0;
  }
  return host.compareTo(minimum) >= 0;
}
