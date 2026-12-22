import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/storage/new_owner_reset_journal.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

const String _manifestAssetKey = 'assets/bundled_skins/manifest.json';
const String _skinId = 'studio.skin';
const String _sourceId = 'vendor-bundle';
const String _assetKey = 'assets/bundled_skins/vendor-bundle.zip';

final bool _realBundledSkinAvailable = File(
  p.join('assets', 'bundled_skins', 'WorkFlow-Skin.zip'),
).existsSync();

String _sourceAssetKey(String sourceId) => 'assets/bundled_skins/$sourceId.zip';

base class _RecordingPreferences extends SharedPreferencesAsyncPlatform {
  final values = <String, Object>{};
  final writes = <String>[];

  void _recordWrite(String key) {
    writes.add(key);
  }

  @override
  Future<void> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async {
    _recordWrite(key);
    values[key] = value;
  }

  @override
  Future<void> setBool(
    String key,
    bool value,
    SharedPreferencesOptions options,
  ) async {
    _recordWrite(key);
    values[key] = value;
  }

  @override
  Future<void> setDouble(
    String key,
    double value,
    SharedPreferencesOptions options,
  ) async {
    _recordWrite(key);
    values[key] = value;
  }

  @override
  Future<void> setInt(
    String key,
    int value,
    SharedPreferencesOptions options,
  ) async {
    _recordWrite(key);
    values[key] = value;
  }

  @override
  Future<void> setStringList(
    String key,
    List<String> value,
    SharedPreferencesOptions options,
  ) async {
    _recordWrite(key);
    values[key] = value;
  }

  @override
  Future<String?> getString(
    String key,
    SharedPreferencesOptions options,
  ) async => values[key] as String?;

  @override
  Future<bool?> getBool(String key, SharedPreferencesOptions options) async =>
      values[key] as bool?;

  @override
  Future<double?> getDouble(
    String key,
    SharedPreferencesOptions options,
  ) async => values[key] as double?;

  @override
  Future<int?> getInt(String key, SharedPreferencesOptions options) async =>
      values[key] as int?;

  @override
  Future<List<String>?> getStringList(
    String key,
    SharedPreferencesOptions options,
  ) async => values[key] as List<String>?;

  @override
  Future<void> clear(
    ClearPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) async {
    values.clear();
  }

  @override
  Future<Map<String, Object>> getPreferences(
    GetPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) async => Map<String, Object>.of(values);

  @override
  Future<Set<String>> getKeys(
    GetPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) async => values.keys.toSet();
}

class _MapAssetBundle extends AssetBundle {
  _MapAssetBundle(this.assets);

  final Map<String, Uint8List> assets;
  final List<String> loads = [];

  @override
  Future<ByteData> load(String key) async {
    loads.add(key);
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Unable to load asset: "$key".');
    }
    return ByteData.sublistView(bytes);
  }
}

final class _RecordingSkinFileAccess implements ManagedSkinFileAccess {
  final List<String> calls = [];

  @override
  Future<List<String>> listSubdirectoryNames(String path) async {
    calls.add('listSubdirectoryNames:$path');
    return const [];
  }

  @override
  Future<FileSystemEntityType> entityType(
    String path, {
    bool followLinks = false,
  }) async {
    calls.add('entityType:$path');
    return FileSystemEntityType.notFound;
  }

  @override
  Future<String> linkTarget(String path) async {
    calls.add('linkTarget:$path');
    throw FileSystemException('unexpected link target read', path);
  }

  @override
  Future<String> canonicalPath(String path) async {
    calls.add('canonicalPath:$path');
    throw FileSystemException('unexpected canonical path read', path);
  }

  @override
  Future<String> readBoundedText(String path, {required int maxBytes}) async {
    calls.add('readBoundedText:$path');
    throw FileSystemException('unexpected read', path);
  }

  @override
  Future<void> probeReadableFile(String path) async {
    calls.add('probeReadableFile:$path');
    throw FileSystemException('unexpected probe', path);
  }
}

Uint8List _utf8Bytes(Object value) =>
    Uint8List.fromList(utf8.encode(jsonEncode(value)));

Future<ByteData?> Function(ByteData?) _assetChannel(
  Map<String, List<int>> assets,
) {
  return (message) async {
    final key = const StringCodec().decodeMessage(message);
    final bytes = assets[key];
    if (bytes == null) return null;
    return ByteData.sublistView(Uint8List.fromList(bytes));
  };
}

_MapAssetBundle _bundle({
  required List<String> sourceIds,
  Map<String, Uint8List> sources = const {},
  Object? manifest,
  Uint8List? manifestBytes,
}) {
  return _MapAssetBundle({
    _manifestAssetKey: manifestBytes ?? _utf8Bytes(manifest ?? sourceIds),
    for (final entry in sources.entries)
      _sourceAssetKey(entry.key): entry.value,
  });
}

Uint8List _encodeZip(Archive archive) =>
    Uint8List.fromList(ZipEncoder().encode(archive));

String _entryName(String root, String name) =>
    root.isEmpty ? name : '$root/$name';

Uint8List _skinZip({
  required String id,
  String root = '',
  String manifestName = 'skin-manifest.json',
  String indexHtml = '<html>skin</html>',
  bool includeIndex = true,
  Map<String, String> files = const {},
  List<ArchiveFile> extraEntries = const [],
  CompressionType? compression,
  Map<String, Object?>? manifest,
}) {
  final archive = Archive();
  if (root.isNotEmpty) {
    archive.addFile(ArchiveFile.directory('$root/'));
  }
  archive.addFile(
    ArchiveFile.string(
      _entryName(root, manifestName),
      jsonEncode(manifest ?? {'id': id, 'name': id}),
    ),
  );
  if (includeIndex) {
    archive.addFile(
      ArchiveFile.string(_entryName(root, 'index.html'), indexHtml),
    );
  }
  files.forEach((name, content) {
    archive.addFile(ArchiveFile.string(_entryName(root, name), content));
  });
  for (final entry in extraEntries) {
    archive.addFile(entry);
  }
  if (compression != null) {
    for (final entry in archive) {
      entry.compression = compression;
    }
  }
  return _encodeZip(archive);
}

bool _matchesAt(Uint8List bytes, int offset, List<int> pattern) {
  if (offset + pattern.length > bytes.length) return false;
  for (var index = 0; index < pattern.length; index++) {
    if (bytes[offset + index] != pattern[index]) return false;
  }
  return true;
}

int? _centralEntryOffset(Uint8List zip, String name) {
  const centralSignature = [0x50, 0x4b, 0x01, 0x02];
  final encodedName = utf8.encode(name);
  for (var offset = 0; offset + 46 <= zip.length; offset++) {
    if (!_matchesAt(zip, offset, centralSignature)) continue;
    final nameLength = zip[offset + 28] | (zip[offset + 29] << 8);
    if (nameLength != encodedName.length) continue;
    if (!_matchesAt(zip, offset + 46, encodedName)) continue;
    return offset;
  }
  return null;
}

int _uint32At(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

void _writeUint32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xff;
  bytes[offset + 1] = (value >> 8) & 0xff;
  bytes[offset + 2] = (value >> 16) & 0xff;
  bytes[offset + 3] = (value >> 24) & 0xff;
}

int _localHeaderOffset(Uint8List zip, String name) {
  final offset = _centralEntryOffset(zip, name);
  if (offset == null) fail('central directory entry "$name" not found');
  return _uint32At(zip, offset + 42);
}

int _localPayloadOffset(Uint8List zip, String name) {
  final localHeader = _localHeaderOffset(zip, name);
  final nameLength = zip[localHeader + 26] | (zip[localHeader + 27] << 8);
  final extraLength = zip[localHeader + 28] | (zip[localHeader + 29] << 8);
  return localHeader + 30 + nameLength + extraLength;
}

int _centralCrc(Uint8List zip, String name) {
  final offset = _centralEntryOffset(zip, name);
  if (offset == null) fail('central directory entry "$name" not found');
  return _uint32At(zip, offset + 16);
}

Uint8List _patchCentralCrc(Uint8List zip, String name, int crc32) {
  final bytes = Uint8List.fromList(zip);
  final offset = _centralEntryOffset(bytes, name);
  if (offset == null) fail('central directory entry "$name" not found');
  _writeUint32(bytes, offset + 16, crc32);
  return bytes;
}

Uint8List _patchLocalCrc(Uint8List zip, String name, int crc32) {
  final bytes = Uint8List.fromList(zip);
  _writeUint32(bytes, _localHeaderOffset(bytes, name) + 14, crc32);
  return bytes;
}

Uint8List _corruptEntryPayload(Uint8List zip, String name) {
  final bytes = Uint8List.fromList(zip);
  final offset = _centralEntryOffset(bytes, name);
  if (offset == null) fail('central directory entry "$name" not found');
  final payloadStart = _localPayloadOffset(bytes, name);
  final compressedSize = _uint32At(bytes, offset + 20);
  for (var index = 0; index < compressedSize; index++) {
    bytes[payloadStart + index] = 0xbe;
  }
  return bytes;
}

final class _ObservedState {
  _ObservedState(this.preferences, this.files);

  final Map<String, Object> preferences;
  final Map<String, String> files;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RecordingPreferences platform;
  late Directory workspace;
  late Directory webUiDir;
  late SettingsController settings;

  setUp(() {
    platform = _RecordingPreferences();
    SharedPreferencesAsyncPlatform.instance = platform;
    SharedPreferences.resetStatic();

    workspace = Directory.systemTemp.createTempSync('retained_acquisition');
    webUiDir = Directory(p.join(workspace.path, 'web-ui'))..createSync();
    File(p.join(workspace.path, 'new-owner-reset-journal.json'))
        .writeAsStringSync('{"state":"resetting","stage":"deletion"}');
    File(p.join(workspace.path, 'streamline_bridge.sqlite'))
        .writeAsStringSync('sqlite-canary');
    platform.values[SettingsKeys.defaultSkinId.name] = _skinId;
    platform.values[SettingsKeys.telemetryConsent.name] = true;

    settings = SettingsController(SharedPreferencesSettingsService());

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => workspace.path,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    SharedPreferencesAsyncPlatform.instance = null;
    SharedPreferences.resetStatic();
    if (workspace.existsSync()) workspace.deleteSync(recursive: true);
  });

  WebUIStorage newStorage({
    AssetBundle? assets,
    ManagedSkinFileAccess? access,
  }) {
    final storage = WebUIStorage(
      settings,
      webUIDir: webUiDir,
      bundledSkinAssets: assets,
      skinFileAccess: access,
    );
    storage.debugInitWithWebUIDir(webUiDir);
    return storage;
  }

  Future<WebUIStorage> initializedStorage({AssetBundle? assets}) async {
    final storage = WebUIStorage(
      settings,
      webUIDir: webUiDir,
      bundledSkinAssets: assets,
    );
    await storage.initialize(downloadRemote: false);
    return storage;
  }

  RetainedSkinReference journalReference({
    String skinId = _skinId,
    String packageId = _assetKey,
  }) => RetainedSkinReference.fromJson(
    jsonDecode(jsonEncode({'skinId': skinId, 'packageId': packageId})),
  );

  Future<CleanSkinSourceAcquisition> acquire(
    WebUIStorage storage,
    RetainedSkinReference reference,
  ) => storage.acquireCleanBundledSkinSource(
    skinId: reference.skinId,
    manifestId: reference.manifestId,
    bundledAssetKey: reference.packageId,
  );

  Future<String> installArchive(WebUIStorage storage, Uint8List bytes) async {
    final source = File(
      p.join(
        workspace.path,
        'acquired-${DateTime.now().microsecondsSinceEpoch}.zip',
      ),
    )..writeAsBytesSync(bytes);
    try {
      return await storage.installFromPath(source.path);
    } finally {
      source.deleteSync();
    }
  }

  Map<String, String> treeSnapshot() => {
    for (final entity in workspace.listSync(
      recursive: true,
      followLinks: false,
    ))
      p.relative(entity.path, from: workspace.path): entity is File
          ? base64Encode(entity.readAsBytesSync())
          : entity is Link
          ? 'link:${entity.targetSync()}'
          : 'directory',
  };

  _ObservedState observeState() =>
      _ObservedState(Map<String, Object>.of(platform.values), treeSnapshot());

  void expectNoStateChange(_ObservedState before) {
    expect(platform.values, before.preferences, reason: 'preferences changed');
    expect(platform.writes, isEmpty, reason: 'preferences were written');
    expect(treeSnapshot(), before.files, reason: 'files changed');
  }

  group('acquired clean bundled sources', () {
    test('reacquires a flat bundled ZIP whose asset filename differs from its '
        'declared id, then installs and qualifies it', () async {
      final zip = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'console.log("skin");'},
      );
      final access = _RecordingSkinFileAccess();
      final bundle = _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip});
      final storage = newStorage(assets: bundle);
      expect(webUiDir.existsSync(), isTrue);
      expect(storage.installedSkins, isEmpty);
      expect(
        Directory(p.join(webUiDir.path, _skinId)).existsSync(),
        isFalse,
        reason: 'the positive case must not need an installed package',
      );
      final before = observeState();

      final reference = journalReference();
      final result = await acquire(
        newStorage(assets: bundle, access: access),
        reference,
      );

      expect(result.isAcquired, isTrue);
      expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
      expect(result.skinId, _skinId);
      expect(result.bundledAssetKey, _assetKey);
      expect(listEquals(result.archiveBytes, zip), isTrue);
      expect(access.calls, isEmpty, reason: 'the operation read the package');
      expectNoStateChange(before);

      final installedId = await installArchive(storage, result.archiveBytes!);
      expect(installedId, isNot(_skinId));
      expect(installedId, startsWith('$_skinId--local-'));
      expect(
        storage.getSkin(installedId)!.manifestId,
        _skinId,
        reason:
            'an uninitialized local installer keeps the declared manifest id',
      );

      final qualification = await storage.qualifyCleanBundledSkinSource(
        installedId,
      );
      expect(qualification.status, CleanSkinSourceStatus.qualified);
      expect(qualification.skinId, installedId);
      expect(qualification.manifestId, _skinId);
      expect(qualification.bundledAssetKey, reference.packageId);
      expect(platform.writes, isEmpty, reason: 'preferences were written');
    });

    test('reacquires a single-wrapper bundled ZIP and qualifies it after '
        'installation', () async {
      final zip = _skinZip(
        id: _skinId,
        root: 'studio-skin-main',
        files: {'src/style.css': 'body {}'},
      );
      final storage = newStorage(
        assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip}),
      );

      final reference = journalReference();
      final result = await acquire(storage, reference);

      expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
      expect(listEquals(result.archiveBytes, zip), isTrue);

      final installedId = await installArchive(storage, result.archiveBytes!);
      final qualification = await storage.qualifyCleanBundledSkinSource(
        installedId,
      );
      expect(qualification.status, CleanSkinSourceStatus.qualified);
      expect(qualification.bundledAssetKey, reference.packageId);
    });

    test(
      'loads only the build manifest and the exact referenced asset',
      () async {
        final zip = _skinZip(id: _skinId);
        final bundle = _bundle(
          sourceIds: [_sourceId, 'decoy-bundle'],
          sources: {
            _sourceId: zip,
            'decoy-bundle': _skinZip(
              id: _skinId,
              indexHtml: '<html>decoy</html>',
            ),
          },
        );
        final storage = newStorage(assets: bundle);

        final result = await acquire(storage, journalReference());

        expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
        expect(bundle.loads, [_manifestAssetKey, _assetKey]);
        expect(listEquals(result.archiveBytes, zip), isTrue);
      },
    );

    test(
      'acquires the real bundled asset whose filename differs from its '
      'declared id',
      () async {
        final zip = File(p.join('assets', 'bundled_skins', 'WorkFlow-Skin.zip'))
            .readAsBytesSync();
        final storage = newStorage();

        final reference = journalReference(
          skinId: 'workflow-skin',
          packageId: _sourceAssetKey('WorkFlow-Skin'),
        );
        final result = await acquire(storage, reference);

        expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
        expect(result.skinId, 'workflow-skin');
        expect(result.bundledAssetKey, _sourceAssetKey('WorkFlow-Skin'));
        expect(listEquals(result.archiveBytes, zip), isTrue);

        final installedId = await installArchive(storage, result.archiveBytes!);
        final qualification = await storage.qualifyCleanBundledSkinSource(
          installedId,
        );
        expect(qualification.status, CleanSkinSourceStatus.qualified);
        expect(qualification.bundledAssetKey, reference.packageId);
      },
      skip: _realBundledSkinAvailable
          ? null
          : 'local-only control: assets/bundled_skins is an ignored build '
                'output absent on a fresh checkout and stubbed by CI',
    );

    test(
      'returns a defensive copy whose mutation cannot alter anything',
      () async {
        final zip = _skinZip(
          id: _skinId,
          files: {'assets/app.js': 'console.log("skin");'},
        );
        final bundle = _bundle(
          sourceIds: [_sourceId],
          sources: {_sourceId: zip},
        );
        final storage = newStorage(assets: bundle);
        final reference = journalReference();

        final first = await acquire(storage, reference);
        expect(first.status, CleanSkinSourceAcquisitionStatus.acquired);
        final exposed = first.archiveBytes!;
        final validated = Uint8List.fromList(exposed);
        exposed[0] ^= 0xff;
        exposed[exposed.length - 1] ^= 0xff;

        expect(
          listEquals(first.archiveBytes, validated),
          isTrue,
          reason: 'returned bytes alias the validated snapshot',
        );
        expect(
          listEquals(bundle.assets[_assetKey], validated),
          isTrue,
          reason: 'returned bytes alias the build asset',
        );

        final second = await acquire(storage, reference);
        expect(second.status, CleanSkinSourceAcquisitionStatus.acquired);
        expect(listEquals(second.archiveBytes, validated), isTrue);
        expect(identical(second.archiveBytes, first.archiveBytes), isFalse);
      },
    );

    test(
      'does not track a later mutation of the source bundle buffer',
      () async {
        final zip = _skinZip(
          id: _skinId,
          files: {'assets/app.js': 'console.log("skin");'},
          compression: CompressionType.none,
        );
        final original = Uint8List.fromList(zip);
        final bundle = _bundle(
          sourceIds: [_sourceId],
          sources: {_sourceId: zip},
        );
        final storage = newStorage(assets: bundle);

        final result = await acquire(storage, journalReference());

        expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
        final buffer = bundle.assets[_assetKey]!;
        buffer[_localPayloadOffset(buffer, 'index.html')] ^= 0xff;
        expect(
          listEquals(buffer, original),
          isFalse,
          reason: 'the acquisition did not read the source bundle buffer',
        );
        expect(
          listEquals(result.archiveBytes, original),
          isTrue,
          reason: 'acquired bytes alias the source bundle buffer',
        );

        final again = await acquire(storage, journalReference());
        expect(
          again.status,
          CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
          reason: 'the owner no longer reads the source bundle',
        );
        expect(again.archiveBytes, isNull);
      },
    );

    test('acquires on an uninitialized owner without resolving application '
        'directories or reading the managed filesystem', () async {
      final zip = _skinZip(id: _skinId);
      final bundle = _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip});
      final access = _RecordingSkinFileAccess();
      var pathProviderCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async {
              pathProviderCalls++;
              return workspace.path;
            },
          );
      final storage = WebUIStorage(
        settings,
        bundledSkinAssets: bundle,
        skinFileAccess: access,
      );
      expect(storage.installedSkins, isEmpty);
      final before = observeState();

      final result = await acquire(storage, journalReference());

      expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
      expect(listEquals(result.archiveBytes, zip), isTrue);
      expect(access.calls, isEmpty, reason: 'the operation read the package');
      expect(pathProviderCalls, 0, reason: 'application directories resolved');
      expect(storage.installedSkins, isEmpty);
      expectNoStateChange(before);
    });

    test('reacquires without reading managed installations, preferences or the '
        'journal', () async {
      final zip = _skinZip(id: _skinId);
      final access = _RecordingSkinFileAccess();
      final storage = newStorage(
        assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip}),
        access: access,
      );
      final before = observeState();

      final result = await acquire(storage, journalReference());

      expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
      expect(access.calls, isEmpty, reason: 'the operation read the package');
      expect(storage.installedSkins, isEmpty);
      expectNoStateChange(before);
    });
  });

  group('declared manifest fields', () {
    for (final field in ['name', 'description', 'version']) {
      test('rejects a declared non-string $field', () async {
        final zip = _skinZip(
          id: _skinId,
          manifest: {'id': _skinId, 'name': _skinId, field: 7},
        );
        final bundle = _bundle(
          sourceIds: [_sourceId],
          sources: {_sourceId: zip},
        );
        final storage = newStorage(assets: bundle);
        final before = observeState();

        final result = await acquire(storage, journalReference());

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
          reason: 'a non-string "$field" was accepted',
        );
        expect(result.isAcquired, isFalse);
        expect(result.archiveBytes, isNull);
        expect(result.skinId, isNull);
        expect(result.bundledAssetKey, isNull);
        expectNoStateChange(before);
      });
    }

    test(
      'acquires a flat source whose optional fields are omitted or null',
      () async {
        final zip = _skinZip(
          id: _skinId,
          manifest: {'id': _skinId, 'description': null},
        );
        final storage = newStorage(
          assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip}),
        );
        final reference = journalReference();

        final result = await acquire(storage, reference);

        expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
        expect(listEquals(result.archiveBytes, zip), isTrue);

        final installedId = await installArchive(storage, result.archiveBytes!);
        expect(storage.getSkin(installedId)?.name, installedId);
        expect(storage.getSkin(installedId)?.manifestId, _skinId);
        expect(storage.getSkin(installedId)?.description, isNull);
        expect(storage.getSkin(installedId)?.version, isNull);
        final qualification = await storage.qualifyCleanBundledSkinSource(
          installedId,
        );
        expect(qualification.status, CleanSkinSourceStatus.qualified);
      },
    );

    test('acquires a wrapped source whose optional fields are null', () async {
      final zip = _skinZip(
        id: _skinId,
        root: 'studio-skin-main',
        manifest: {
          'id': _skinId,
          'name': 'Studio Skin',
          'description': null,
          'version': null,
        },
      );
      final storage = newStorage(
        assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip}),
      );
      final reference = journalReference();

      final result = await acquire(storage, reference);

      expect(result.status, CleanSkinSourceAcquisitionStatus.acquired);
      expect(listEquals(result.archiveBytes, zip), isTrue);

      final installedId = await installArchive(storage, result.archiveBytes!);
      expect(storage.getSkin(installedId)?.name, 'Studio Skin');
      expect(storage.getSkin(installedId)?.description, isNull);
      expect(storage.getSkin(installedId)?.version, isNull);
      final qualification = await storage.qualifyCleanBundledSkinSource(
        installedId,
      );
      expect(qualification.status, CleanSkinSourceStatus.qualified);
    });
  });

  group('rejected reacquisitions', () {
    test('rejects an invalid skin id without asset access', () async {
      final zip = _skinZip(id: _skinId);
      final bundle = _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip});
      final storage = newStorage(assets: bundle);

      for (final skinId in [
        '',
        '../escape',
        'nested/id',
        '.webui-install-staging',
      ]) {
        final result = await storage.acquireCleanBundledSkinSource(
          skinId: skinId,
          bundledAssetKey: _assetKey,
        );

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.invalidSkinId,
          reason: 'skin id "$skinId" was accepted',
        );
        expect(result.isAcquired, isFalse);
        expect(result.archiveBytes, isNull);
        expect(result.skinId, isNull);
        expect(result.bundledAssetKey, isNull);
      }
      expect(bundle.loads, isEmpty);
    });

    test('rejects invalid bundled asset keys without asset access', () async {
      final zip = _skinZip(id: _skinId);
      final bundle = _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip});
      final storage = newStorage(assets: bundle);

      for (final key in [
        '',
        _manifestAssetKey,
        'assets/bundled_skins/$_sourceId',
        'assets/bundled_skins/../$_sourceId.zip',
        'assets/bundled_skins/nested/$_sourceId.zip',
        'other/bundled_skins/$_sourceId.zip',
      ]) {
        final result = await storage.acquireCleanBundledSkinSource(
          skinId: _skinId,
          bundledAssetKey: key,
        );

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.invalidBundledAssetKey,
          reason: 'asset key "$key" was accepted',
        );
        expect(result.archiveBytes, isNull);
      }
      expect(bundle.loads, isEmpty);
    });

    test('rejects an unavailable build manifest', () async {
      final storage = newStorage(assets: _MapAssetBundle({}));
      final before = observeState();

      final result = await acquire(storage, journalReference());

      expect(
        result.status,
        CleanSkinSourceAcquisitionStatus.bundledManifestUnavailable,
      );
      expect(result.archiveBytes, isNull);
      expectNoStateChange(before);
    });

    test('rejects a malformed build manifest', () async {
      final unavailable = [
        Uint8List.fromList(utf8.encode('not json')),
        _utf8Bytes([_sourceId, 7]),
      ];
      for (final manifestBytes in unavailable) {
        final bundle = _bundle(
          sourceIds: [_sourceId],
          sources: {_sourceId: _skinZip(id: _skinId)},
          manifestBytes: manifestBytes,
        );
        final storage = newStorage(assets: bundle);

        final result = await acquire(storage, journalReference());

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.bundledManifestUnavailable,
        );
        expect(result.archiveBytes, isNull);
        expect(bundle.loads, [_manifestAssetKey]);
      }

      final empty = _bundle(
        sourceIds: [_sourceId],
        sources: {_sourceId: _skinZip(id: _skinId)},
        manifestBytes: _utf8Bytes(<Object>[]),
      );
      final result = await acquire(
        newStorage(assets: empty),
        journalReference(),
      );

      expect(
        result.status,
        CleanSkinSourceAcquisitionStatus.bundledSourceUnlisted,
      );
      expect(empty.loads, [_manifestAssetKey]);
    });

    test('rejects a source the build manifest does not list', () async {
      final zip = _skinZip(id: _skinId);
      final bundle = _bundle(
        sourceIds: ['other-source'],
        sources: {_sourceId: zip, 'other-source': zip},
      );
      final storage = newStorage(assets: bundle);

      final result = await acquire(storage, journalReference());

      expect(
        result.status,
        CleanSkinSourceAcquisitionStatus.bundledSourceUnlisted,
      );
      expect(result.archiveBytes, isNull);
      expect(bundle.loads, [
        _manifestAssetKey,
      ], reason: 'an unlisted source was inspected');
    });

    test(
      'rejects an unavailable referenced asset without substituting a listed '
      'source with the same declared id',
      () async {
        final substitute = _skinZip(id: _skinId);
        final bundle = _bundle(
          sourceIds: [_sourceId, 'decoy-bundle'],
          sources: {'decoy-bundle': substitute},
        );
        final storage = newStorage(assets: bundle);

        final result = await acquire(storage, journalReference());

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.bundledSourceUnavailable,
        );
        expect(result.archiveBytes, isNull);
        expect(result.bundledAssetKey, isNull);
        expect(bundle.loads, [
          _manifestAssetKey,
          _assetKey,
        ], reason: 'an unlisted substitute source was inspected');
      },
    );

    test(
      'rejects a declared id mismatch without substituting a matching listed '
      'source',
      () async {
        final mismatched = _skinZip(id: 'other.skin');
        final matching = _skinZip(id: _skinId);
        final bundle = _bundle(
          sourceIds: [_sourceId, 'decoy-bundle'],
          sources: {_sourceId: mismatched, 'decoy-bundle': matching},
        );
        final storage = newStorage(assets: bundle);

        final result = await acquire(storage, journalReference());

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.declaredSkinIdMismatch,
        );
        expect(result.archiveBytes, isNull);
        expect(result.skinId, isNull);
        expect(bundle.loads, [
          _manifestAssetKey,
          _assetKey,
        ], reason: 'another source was substituted for the referenced asset');
      },
    );

    test('rejects corrupted non-manifest content', () async {
      final zip = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'console.log("skin");'},
        compression: CompressionType.none,
      );
      final corrupted = _corruptEntryPayload(zip, 'assets/app.js');
      expect(corrupted.length, zip.length);
      final storage = newStorage(
        assets: _bundle(
          sourceIds: [_sourceId],
          sources: {_sourceId: corrupted},
        ),
      );

      final result = await acquire(storage, journalReference());

      expect(
        result.status,
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
      expect(result.archiveBytes, isNull);
    });

    test('rejects a reconciled-checksum mismatch', () async {
      final zip = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'console.log("skin");'},
        compression: CompressionType.none,
      );
      final wrongCrc = _centralCrc(zip, 'assets/app.js') ^ 0x01010101;
      final tampered = _patchLocalCrc(
        _patchCentralCrc(zip, 'assets/app.js', wrongCrc),
        'assets/app.js',
        wrongCrc,
      );
      final storage = newStorage(
        assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: tampered}),
      );

      final result = await acquire(storage, journalReference());

      expect(
        result.status,
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
      expect(result.archiveBytes, isNull);
    });

    test('rejects a malformed layout', () async {
      final traversing = _skinZip(
        id: _skinId,
        extraEntries: [ArchiveFile.string('../escape.js', 'x')],
      );
      final backslash = _skinZip(
        id: _skinId,
        extraEntries: [ArchiveFile.string('assets\\app.js', 'x')],
      );
      for (final zip in [traversing, backslash]) {
        final storage = newStorage(
          assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip}),
        );

        final result = await acquire(storage, journalReference());

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
        );
        expect(result.archiveBytes, isNull);
      }
    });

    test('rejects a missing entrypoint', () async {
      final zip = _skinZip(id: _skinId, includeIndex: false);
      final storage = newStorage(
        assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip}),
      );

      final result = await acquire(storage, journalReference());

      expect(
        result.status,
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
      expect(result.archiveBytes, isNull);
    });

    test('rejects an empty entrypoint', () async {
      final zip = _skinZip(id: _skinId, indexHtml: '');
      final storage = newStorage(
        assets: _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip}),
      );

      final result = await acquire(storage, journalReference());

      expect(
        result.status,
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
      expect(result.archiveBytes, isNull);
    });

    test(
      'rejects an oversized source that is otherwise a qualified package',
      () async {
        final zip = _skinZip(
          id: _skinId,
          files: {
            for (var index = 0; index < 3; index++)
              'assets/padding$index.bin': 'a' * (11 * 1024 * 1024),
          },
          compression: CompressionType.none,
        );
        expect(zip.length, greaterThan(32 * 1024 * 1024));
        final bundle = _bundle(
          sourceIds: [_sourceId],
          sources: {_sourceId: zip},
        );
        final storage = newStorage(assets: bundle);
        final before = observeState();

        final result = await acquire(storage, journalReference());

        expect(
          result.status,
          CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
        );
        expect(result.archiveBytes, isNull);
        expect(result.skinId, isNull);
        expect(bundle.loads, [_manifestAssetKey, _assetKey]);
        expectNoStateChange(before);
      },
    );
  });

  group('installation-specific retained references', () {
    test('accepts an installation id with a separate manifest id', () {
      final reference = RetainedSkinReference.fromJson({
        'skinId': '$_skinId--local-fork',
        'manifestId': _skinId,
        'packageId': _assetKey,
      });

      expect(reference.skinId, '$_skinId--local-fork');
      expect(reference.manifestId, _skinId);
      expect(reference.packageId, _assetKey);
    });

    test(
      'legacy retained skin without manifest id defaults to its skin id',
      () {
        final reference = RetainedSkinReference.fromJson({
          'skinId': _skinId,
          'packageId': _assetKey,
        });

        expect(reference.skinId, _skinId);
        expect(reference.manifestId, _skinId);
        expect(reference.packageId, _assetKey);
      },
    );

    test('acquires and replays a bundled package by installation and manifest '
        'identity separately', () async {
      final zip = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'console.log("skin");'},
      );
      final bundle = _bundle(sourceIds: [_sourceId], sources: {_sourceId: zip});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler(
        'flutter/assets',
        _assetChannel({
          _manifestAssetKey: utf8.encode(jsonEncode([_sourceId])),
          _assetKey: zip,
        }),
      );
      addTearDown(() {
        messenger.setMockMessageHandler('flutter/assets', null);
        rootBundle.evict(_manifestAssetKey);
        rootBundle.evict(_assetKey);
      });
      final storage = await initializedStorage(assets: bundle);
      expect(storage.getSkin(_skinId)?.isBundled, isTrue);
      final installedId = await installArchive(storage, zip);
      expect(installedId, isNot(_skinId));
      final reference = RetainedSkinReference(
        skinId: installedId,
        manifestId: _skinId,
        packageId: _assetKey,
      );

      final acquisition = await acquire(storage, reference);
      expect(acquisition.status, CleanSkinSourceAcquisitionStatus.acquired);
      expect(acquisition.skinId, installedId);
      expect(acquisition.manifestId, _skinId);
      expect(listEquals(acquisition.archiveBytes, zip), isTrue);

      final qualification = await storage.qualifyCleanBundledSkinSource(
        installedId,
      );
      expect(qualification.status, CleanSkinSourceStatus.qualified);
      expect(qualification.skinId, installedId);
      expect(qualification.manifestId, _skinId);

      final wrongManifest = await storage.acquireCleanBundledSkinSource(
        skinId: installedId,
        manifestId: 'other.skin',
        bundledAssetKey: _assetKey,
      );
      expect(
        wrongManifest.status,
        CleanSkinSourceAcquisitionStatus.declaredSkinIdMismatch,
      );

      final retained = NewOwnerResetRetainedConfiguration.fromJson({
        'preferredMachineId': null,
        'preferredScaleId': 'usb-hds:any',
        'skin': reference.toJson(),
        'machineMetadata': null,
        'scaleMetadata': null,
      }, schemaVersion: newOwnerResetJournalSchemaVersion);
      final recoveryRoot = Directory(p.join(workspace.path, 'recovery'))
        ..createSync();
      final store = NewOwnerResetJournalFileStore(
        File(p.join(recoveryRoot.path, newOwnerResetJournalFileName)),
      );
      final prepared = store.prepareRetainedRecovery(
        recoveryRoot: recoveryRoot,
        retained: retained,
        acquisition: acquisition,
      );
      expect(prepared.published, isTrue);

      final readback = store.readPreparedRetainedRecovery(
        recoveryRoot: recoveryRoot,
      );
      expect(readback, isA<NewOwnerPreparedRetentionRetained>());
      final retainedReadback = readback as NewOwnerPreparedRetentionRetained;
      expect(retainedReadback.retained.skin!.skinId, installedId);
      expect(retainedReadback.retained.skin!.manifestId, _skinId);
      expect(retainedReadback.package.skinId, installedId);
      expect(listEquals(retainedReadback.archiveBytes, zip), isTrue);
    });
  });
}
