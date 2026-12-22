import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/util/safe_path.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';

class PluginPackageException extends UserFacingFormatException {
  PluginPackageException(super.message);

  @override
  String toString() => message;
}

class PluginPackage {
  final Directory root;
  final PluginManifest manifest;
  final Map<String, dynamic> manifestJson;

  const PluginPackage({
    required this.root,
    required this.manifest,
    required this.manifestJson,
  });
}

const _manifestName = 'manifest.json';
const _sourceName = 'plugin.js';

PluginPackage resolvePluginPackage(
  Directory staged, {
  String hostVersion = BuildInfo.version,
}) {
  if (!staged.existsSync()) {
    throw PluginPackageException(
      'Plugin package not found. Check its location.',
    );
  }

  final root = _resolveRoot(staged);

  if (!File('${root.path}/$_sourceName').existsSync()) {
    throw PluginPackageException('Plugin package has no $_sourceName');
  }

  final Map<String, dynamic> manifestJson;
  final PluginManifest manifest;
  try {
    manifestJson = jsonDecode(
      File('${root.path}/$_manifestName').readAsStringSync(),
    ) as Map<String, dynamic>;
    final header = readPluginManifestHeader(manifestJson);
    final compatibility = evaluatePluginCompatibility(
      minDecaidVersion: header.minDecaidVersion,
      hostVersion: hostVersion,
      pluginId: header.id,
    );
    if (!compatibility.compatible) {
      throw PluginIncompatibleException(
        pluginId: header.id,
        pluginVersion: header.version,
        minDecaidVersion: compatibility.minDecaidVersion!,
        hostVersion: hostVersion,
      );
    }
    manifest = PluginManifest.fromJson(manifestJson);
  } on PluginIncompatibleException {
    rethrow;
  } catch (e, st) {
    Logger('PluginPackage').warning('Invalid plugin manifest', e, st);
    throw PluginPackageException(
      'The plugin manifest is invalid. Check the package and try again.',
    );
  }

  if (!isSafePathComponent(manifest.id)) {
    throw PluginPackageException(
      'Unsafe plugin id: must be a single safe path component',
    );
  }

  return PluginPackage(
    root: root,
    manifest: manifest,
    manifestJson: manifestJson,
  );
}

String pluginPackageContentDigest(Directory root) {
  final files = <String, List<int>>{};
  void collect(Directory directory, String prefix) {
    for (final entity in directory.listSync()) {
      final name = p.basename(entity.path);
      final relative = prefix.isEmpty ? name : '$prefix/$name';
      if (entity is Directory) {
        collect(entity, relative);
      } else if (entity is File) {
        if (prefix.isEmpty && name == pluginSourceMetadataFileName) continue;
        files[relative] = entity.readAsBytesSync();
      }
    }
  }

  collect(root, '');
  final paths = files.keys.toList()..sort();
  final builder = BytesBuilder(copy: false);
  void addFramed(List<int> bytes) {
    final length = bytes.length;
    builder.add([
      (length >> 24) & 0xff,
      (length >> 16) & 0xff,
      (length >> 8) & 0xff,
      length & 0xff,
    ]);
    builder.add(bytes);
  }

  for (final path in paths) {
    addFramed(utf8.encode(path));
    addFramed(files[path]!);
  }
  return sha256.convert(builder.takeBytes()).toString();
}

Directory _resolveRoot(Directory staged) {
  if (File('${staged.path}/$_manifestName').existsSync()) return staged;

  final candidates = staged
      .listSync()
      .whereType<Directory>()
      .where((dir) => File('${dir.path}/$_manifestName').existsSync())
      .toList();

  if (candidates.length == 1) return candidates.single;
  if (candidates.isEmpty) {
    throw PluginPackageException('Plugin package has no $_manifestName');
  }
  throw PluginPackageException(
    'Plugin package has ${candidates.length} plugin roots; '
    'expected exactly one',
  );
}
