import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/src/util/remote_error.dart';
import 'package:reaprime/src/util/remote_update_exception.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';
import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/github_request.dart';
import 'package:reaprime/src/services/release_request.dart';
import 'package:reaprime/src/services/mirror_release_resolver.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/services/storage/app_directories.dart';
import 'package:reaprime/src/util/safe_path.dart';
import 'package:reaprime/src/webui_support/webui_zip_support.dart';

class WebUIReaMetadata {
  final String skinId;
  final String? sourceUrl;
  final String? lastModified;
  final String? etag;
  final String? commitHash;
  final String? releaseAssetName;
  final bool? includePrerelease;
  final String? installedVersion;
  final DateTime installedAt;
  final DateTime? lastChecked;

  WebUIReaMetadata({
    required this.skinId,
    this.sourceUrl,
    this.lastModified,
    this.etag,
    this.commitHash,
    this.releaseAssetName,
    this.includePrerelease,
    this.installedVersion,
    required this.installedAt,
    this.lastChecked,
  });

  factory WebUIReaMetadata.fromJson(Map<String, dynamic> json) {
    return WebUIReaMetadata(
      skinId: json['skinId'] as String,
      sourceUrl: json['sourceUrl'] as String?,
      lastModified: json['lastModified'] as String?,
      etag: json['etag'] as String?,
      commitHash: json['commitHash'] as String?,
      releaseAssetName: json['releaseAssetName'] as String?,
      includePrerelease: json['includePrerelease'] as bool?,
      installedAt: DateTime.parse(json['installedAt'] as String),
      lastChecked: json['lastChecked'] != null
          ? DateTime.parse(json['lastChecked'] as String)
          : null,
    );
  }

  /// On-disk parse for `.rea_metadata.json`; `installedVersion` is recorded
  /// only there and never in the public skin JSON.
  factory WebUIReaMetadata.fromStorageJson(Map<String, dynamic> json) {
    return WebUIReaMetadata.fromJson(json)
        .copyWith(installedVersion: json['installedVersion'] as String?);
  }

  Map<String, dynamic> toJson() {
    return {
      'skinId': skinId,
      'sourceUrl': sourceUrl,
      'lastModified': lastModified,
      'etag': etag,
      'commitHash': commitHash,
      'releaseAssetName': releaseAssetName,
      'includePrerelease': includePrerelease,
      'installedAt': installedAt.toIso8601String(),
      'lastChecked': lastChecked?.toIso8601String(),
    };
  }

  /// On-disk shape for `.rea_metadata.json`; the public skin JSON from [toJson]
  /// stays free of `installedVersion`.
  Map<String, dynamic> toStorageJson() {
    return {
      ...toJson(),
      if (installedVersion != null) 'installedVersion': installedVersion,
    };
  }

  WebUIReaMetadata copyWith({
    String? sourceUrl,
    String? lastModified,
    String? etag,
    String? commitHash,
    String? releaseAssetName,
    bool? includePrerelease,
    String? installedVersion,
    DateTime? installedAt,
    DateTime? lastChecked,
    bool clearReleaseAssetName = false,
  }) {
    return WebUIReaMetadata(
      skinId: skinId,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      lastModified: lastModified ?? this.lastModified,
      etag: etag ?? this.etag,
      commitHash: commitHash ?? this.commitHash,
      releaseAssetName: clearReleaseAssetName
          ? null
          : releaseAssetName ?? this.releaseAssetName,
      includePrerelease: includePrerelease ?? this.includePrerelease,
      installedVersion: installedVersion ?? this.installedVersion,
      installedAt: installedAt ?? this.installedAt,
      lastChecked: lastChecked ?? this.lastChecked,
    );
  }
}

class WebUISkin {
  final String id;
  final String name;
  final String path;
  final String? description;
  final String? version;
  final bool isBundled;
  final WebUIReaMetadata? reaMetadata;

  WebUISkin({
    required this.id,
    required this.name,
    required this.path,
    this.description,
    this.version,
    this.isBundled = false,
    this.reaMetadata,
  });

  factory WebUISkin.fromJson(Map<String, dynamic> json) {
    return WebUISkin(
      id: json['id'] as String,
      name: json['name'] as String,
      path: json['path'] as String,
      description: json['description'] as String?,
      version: json['version'] as String?,
      isBundled: json['isBundled'] as bool? ?? false,
      reaMetadata: json['reaMetadata'] != null
          ? WebUIReaMetadata.fromJson(
              json['reaMetadata'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'path': path,
      'description': description,
      'version': version,
      'isBundled': isBundled,
      'reaMetadata': reaMetadata?.toJson(),
    };
  }
}

enum ManagedSkinLookupStatus {
  resolved,
  invalidId,
  missing,
  escaped,
  ambiguous,
  unreadable,
}

final class ManagedSkinLookup {
  const ManagedSkinLookup._(
    this.status, {
    this.skinId,
    this.directoryName,
    this.canonicalPath,
  });

  const ManagedSkinLookup.notManaged(ManagedSkinLookupStatus status)
    : this._(status);

  const ManagedSkinLookup.resolved({
    required String skinId,
    required String directoryName,
    required String canonicalPath,
  }) : this._(
         ManagedSkinLookupStatus.resolved,
         skinId: skinId,
         directoryName: directoryName,
         canonicalPath: canonicalPath,
       );

  final ManagedSkinLookupStatus status;
  final String? skinId;
  final String? directoryName;
  final String? canonicalPath;

  bool get isResolved => status == ManagedSkinLookupStatus.resolved;
}

enum CleanSkinSourceStatus {
  qualified,
  invalidSkinId,
  skinSelectionRejected,
  installedPackageUnsafe,
  installedPackageUnreadable,
  bundledManifestUnavailable,
  bundledSourceAbsent,
  bundledSourceAmbiguous,
  bundledSourceUnreadable,
  bundledSourceUnsafe,
  packageContentMismatch,
}

final class CleanSkinSourceQualification {
  const CleanSkinSourceQualification.qualified({
    required this.skinId,
    required this.bundledAssetKey,
  }) : status = CleanSkinSourceStatus.qualified,
       selectionStatus = null;

  const CleanSkinSourceQualification.rejected(
    this.status, {
    this.selectionStatus,
  }) : skinId = null,
       bundledAssetKey = null;

  final CleanSkinSourceStatus status;
  final String? skinId;
  final String? bundledAssetKey;
  final ManagedSkinLookupStatus? selectionStatus;

  bool get isQualified => status == CleanSkinSourceStatus.qualified;
}

enum CleanSkinSourceAcquisitionStatus {
  acquired,
  invalidSkinId,
  invalidBundledAssetKey,
  bundledManifestUnavailable,
  bundledSourceUnlisted,
  bundledSourceUnavailable,
  bundledSourceUnsafe,
  declaredSkinIdMismatch,
}

final class CleanSkinSourceAcquisition {
  const CleanSkinSourceAcquisition._acquired({
    required String this.skinId,
    required String this.bundledAssetKey,
    required Uint8List ownedArchiveBytes,
  }) : status = CleanSkinSourceAcquisitionStatus.acquired,
       _archiveBytes = ownedArchiveBytes;

  const CleanSkinSourceAcquisition._rejected(this.status)
    : assert(status != CleanSkinSourceAcquisitionStatus.acquired),
      skinId = null,
      bundledAssetKey = null,
      _archiveBytes = null;

  final CleanSkinSourceAcquisitionStatus status;
  final String? skinId;
  final String? bundledAssetKey;
  final Uint8List? _archiveBytes;

  bool get isAcquired => status == CleanSkinSourceAcquisitionStatus.acquired;

  Uint8List? get archiveBytes {
    final bytes = _archiveBytes;
    return bytes == null ? null : Uint8List.fromList(bytes);
  }
}

final class _CleanSkinArchiveLayout {
  const _CleanSkinArchiveLayout({required this.headers, required this.sizes});

  final Map<String, ZipFileHeader> headers;
  final Map<String, int> sizes;
}

final class _CleanSkinBundledSource {
  const _CleanSkinBundledSource({
    required this.assetKey,
    required this.headers,
    required this.sizes,
  });

  final String assetKey;
  final Map<String, ZipFileHeader> headers;
  final Map<String, int> sizes;
}

final class _CleanSkinSourceScanResult {
  const _CleanSkinSourceScanResult(this.outcome, [this.source]);

  final _CleanSkinSourceScan outcome;
  final _CleanSkinBundledSource? source;
}

const int _maxSkinManifestBytes = 256 * 1024;

const int _maxBundledSkinSourceCount = 64;
const int _maxBundledSkinArchiveBytes = 32 * 1024 * 1024;
const int _maxCleanSkinSourcesBytes = 128 * 1024 * 1024;
const int _maxCleanSkinEntries = 4096;
const int _maxCleanSkinFileBytes = 16 * 1024 * 1024;
const int _maxCleanSkinPackageBytes = 64 * 1024 * 1024;
const int _maxCleanSkinPackageCompressedBytes = 64 * 1024 * 1024;
const int _maxCleanSkinParseBytes = 4 * 32 * 1024 * 1024;
const int _maxCleanSkinPathDepth = 32;
const int _maxCleanSkinPathLength = 1024;
const String _bundledSkinManifestAssetKey =
    'assets/bundled_skins/manifest.json';
const String _bundledSkinAssetPrefix = 'assets/bundled_skins/';
const String _bundledSkinArchiveSuffix = '.zip';

const List<String> _manifestStringFields = [
  'id',
  'name',
  'description',
  'version',
];

@visibleForTesting
String? invalidSkinManifestField(Map<String, dynamic> manifest) {
  for (final field in _manifestStringFields) {
    final value = manifest[field];
    if (value == null || value is String) continue;
    return field;
  }
  return null;
}

typedef SkinArchiveEntryChecksums = ({
  int crc32,
  int compressedSize,
  int uncompressedSize,
});

@visibleForTesting
bool cleanSkinDataDescriptorMatchesCentralDirectory(
  SkinArchiveEntryChecksums descriptor,
  SkinArchiveEntryChecksums central,
) =>
    descriptor.crc32 == central.crc32 &&
    descriptor.compressedSize == central.compressedSize &&
    descriptor.uncompressedSize == central.uncompressedSize;

const Set<String> _win32ReservedNames = {
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

final class _CleanSkinRejected implements Exception {
  const _CleanSkinRejected();
}

enum _CleanSkinEntryKind { file, directory, link, other }

enum _CleanSkinSourceScan { match, other, unsafe, unreadable }

final class _CleanSkinPathIndex {
  final _spellingByFoldedPath = <String, String>{};
  final _kindByFoldedPath = <String, _CleanSkinEntryKind>{};

  bool add(String path, _CleanSkinEntryKind kind) {
    final components = path.split('/');
    for (var depth = 1; depth <= components.length; depth++) {
      final prefix = components.take(depth).join('/');
      final folded = prefix.toLowerCase();
      final spelling = _spellingByFoldedPath[folded];
      if (spelling == null) {
        _spellingByFoldedPath[folded] = prefix;
        _kindByFoldedPath[folded] = depth == components.length
            ? kind
            : _CleanSkinEntryKind.directory;
        continue;
      }
      if (spelling != prefix || depth == components.length) return false;
      if (_kindByFoldedPath[folded] != _CleanSkinEntryKind.directory) {
        return false;
      }
    }
    return true;
  }
}

final class _BoundedCleanSkinInput extends InputMemoryStream {
  _BoundedCleanSkinInput(super.bytes);

  int _consumed = 0;

  void _consume(int count) {
    if (count > _maxCleanSkinParseBytes - _consumed) {
      throw const _CleanSkinRejected();
    }
    _consumed += count;
    _recordCleanSkinParseReads(_consumed);
  }

  @override
  int readByte() {
    _consume(1);
    return super.readByte();
  }

  @override
  InputStream readBytes(int count) {
    final available = length;
    _consume(count > available ? available : count);
    return super.readBytes(count);
  }
}

final class _BoundedCleanSkinSink implements Sink<List<int>> {
  _BoundedCleanSkinSink(this.maxBytes);

  final int maxBytes;
  final _bytes = BytesBuilder(copy: false);

  int get length => _bytes.length;

  @override
  void add(List<int> chunk) {
    final room = maxBytes - _bytes.length;
    if (chunk.length > room) {
      if (room > 0) _bytes.add(chunk.sublist(0, room));
      throw const _CleanSkinRejected();
    }
    _bytes.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _bytes.takeBytes();
}

bool _isCleanSkinRelativePath(String path) {
  if (path.isEmpty || path.length > _maxCleanSkinPathLength) return false;
  final components = path.split('/');
  if (components.length > _maxCleanSkinPathDepth) return false;
  return components.every(_isCleanSkinPathComponent);
}

bool _isCleanSkinPathComponent(String component) {
  if (component.isEmpty || component == '.' || component == '..') return false;
  for (final unit in component.codeUnits) {
    if (unit < 0x20 || unit > 0x7e) return false;
  }
  if (!isSafePathComponent(component)) return false;
  return !_win32ReservedNames.contains(
    component.split('.').first.toUpperCase(),
  );
}

String? _cleanSkinSourceIdFromAssetKey(String assetKey) {
  if (!assetKey.startsWith(_bundledSkinAssetPrefix)) return null;
  if (!assetKey.endsWith(_bundledSkinArchiveSuffix)) return null;
  final sourceId = assetKey.substring(
    _bundledSkinAssetPrefix.length,
    assetKey.length - _bundledSkinArchiveSuffix.length,
  );
  if (sourceId.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
    return null;
  }
  return isSafePathComponent(sourceId) ? sourceId : null;
}

String _stripCleanSkinTrailingSlashes(String name) {
  var stripped = name;
  while (stripped.isNotEmpty &&
      (stripped.endsWith('/') || stripped.endsWith('\\'))) {
    stripped = stripped.substring(0, stripped.length - 1);
  }
  return stripped;
}

_CleanSkinEntryKind _cleanSkinArchiveEntryKind(ZipFileHeader header) {
  final directoryByName = header.filename.endsWith('/');
  final kindFromName = directoryByName
      ? _CleanSkinEntryKind.directory
      : _CleanSkinEntryKind.file;
  if (header.versionMadeBy >> 8 != 3) return kindFromName;
  final fileType = (header.externalFileAttributes >> 16) & 0xf000;
  if (fileType == 0x0000) return kindFromName;
  if (fileType == 0x4000) {
    return directoryByName
        ? _CleanSkinEntryKind.directory
        : _CleanSkinEntryKind.other;
  }
  if (fileType == 0x8000) {
    return directoryByName
        ? _CleanSkinEntryKind.other
        : _CleanSkinEntryKind.file;
  }
  if (fileType == 0xa000) return _CleanSkinEntryKind.link;
  return _CleanSkinEntryKind.other;
}

Uint8List _readCleanSkinArchiveContent(ZipFileHeader header) {
  final file = header.file;
  if (file == null) throw const _CleanSkinRejected();
  final sink = _BoundedCleanSkinSink(header.uncompressedSize);
  try {
    if (file.compressionMethod == CompressionType.none) {
      sink.add(file.getRawContent());
    } else if (file.compressionMethod == CompressionType.deflate) {
      final decoder = ZLibCodec(gzip: true).decoder
          .startChunkedConversion(sink);
      decoder.add(_cleanSkinGzipFrame(file.getRawContent(), header));
      decoder.close();
    } else {
      throw const _CleanSkinRejected();
    }
    if (sink.length != header.uncompressedSize) {
      throw const _CleanSkinRejected();
    }
    final bytes = sink.takeBytes();
    _recordCleanSkinInflation(bytes.length);
    if (getCrc32(bytes) != header.crc32) throw const _CleanSkinRejected();
    return bytes;
  } on _CleanSkinRejected {
    _recordCleanSkinInflation(sink.length);
    rethrow;
  } catch (_) {
    _recordCleanSkinInflation(sink.length);
    throw const _CleanSkinRejected();
  }
}

Uint8List _cleanSkinGzipFrame(Uint8List compressed, ZipFileHeader header) {
  final crc = header.crc32;
  final size = header.uncompressedSize;
  final frame = BytesBuilder(copy: false)
    ..add(const [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
    ..add(compressed)
    ..add([
      crc & 0xff,
      (crc >> 8) & 0xff,
      (crc >> 16) & 0xff,
      (crc >> 24) & 0xff,
      size & 0xff,
      (size >> 8) & 0xff,
      (size >> 16) & 0xff,
      (size >> 24) & 0xff,
    ]);
  return frame.takeBytes();
}

int _cleanSkinCompressionCode(CompressionType type) => switch (type) {
  CompressionType.none => ZipFile.zipCompressionStore,
  CompressionType.deflate => ZipFile.zipCompressionDeflate,
  CompressionType.bzip2 => ZipFile.zipCompressionBZip2,
};

int _cleanSkinUint16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _cleanSkinUint32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

const int _zip64LocatorSize = 20;
const int _zip64LocatorSignature = 0x07064b50;
const int _cleanSkinZip64Sentinel = 0xffffffff;
const int _cleanSkinZip64ExtraFieldId = 0x0001;

bool _hasCleanSkinZip64ExtraField(Uint8List bytes, int start, int length) {
  var cursor = start;
  final end = start + length;
  while (cursor + 4 <= end) {
    final id = _cleanSkinUint16(bytes, cursor);
    final size = _cleanSkinUint16(bytes, cursor + 2);
    if (id == _cleanSkinZip64ExtraFieldId) return true;
    cursor += 4 + size;
  }
  return false;
}

bool _isZip64LocatorBefore(Uint8List bytes, int eocdOffset) {
  final locatorOffset = eocdOffset - _zip64LocatorSize;
  if (locatorOffset < 0) return false;
  return _cleanSkinUint32(bytes, locatorOffset) == _zip64LocatorSignature;
}

bool _hasEarlierCleanSkinEndOfCentralDirectory(
  Uint8List bytes,
  int eocdOffset,
) {
  for (var offset = 0; offset + 4 <= eocdOffset; offset++) {
    if (_cleanSkinUint32(bytes, offset) == 0x06054b50) return true;
  }
  return false;
}

bool _hasBoundedCleanSkinCentralDirectory(Uint8List bytes) {
  const endSize = 22;
  if (bytes.length < endSize) return false;
  for (var offset = bytes.length - endSize; offset >= 0; offset--) {
    if (bytes[offset] != 0x50 ||
        bytes[offset + 1] != 0x4b ||
        bytes[offset + 2] != 0x05 ||
        bytes[offset + 3] != 0x06) {
      continue;
    }
    if (offset + endSize + _cleanSkinUint16(bytes, offset + 20) !=
        bytes.length) {
      return false;
    }
    if (_hasEarlierCleanSkinEndOfCentralDirectory(bytes, offset)) return false;
    if (_isZip64LocatorBefore(bytes, offset)) return false;
    final entries = _cleanSkinUint16(bytes, offset + 10);
    final size = _cleanSkinUint32(bytes, offset + 12);
    final directoryOffset = _cleanSkinUint32(bytes, offset + 16);
    if (entries == 0 || entries > _maxCleanSkinEntries) return false;
    if (directoryOffset + size > bytes.length) return false;
    var cursor = directoryOffset;
    final end = directoryOffset + size;
    for (var index = 0; index < entries; index++) {
      if (cursor + 46 > end) return false;
      if (bytes[cursor] != 0x50 ||
          bytes[cursor + 1] != 0x4b ||
          bytes[cursor + 2] != 0x01 ||
          bytes[cursor + 3] != 0x02) {
        return false;
      }
      final nameLength = _cleanSkinUint16(bytes, cursor + 28);
      final extraLength = _cleanSkinUint16(bytes, cursor + 30);
      final commentLength = _cleanSkinUint16(bytes, cursor + 32);
      if (_cleanSkinUint32(bytes, cursor + 20) == _cleanSkinZip64Sentinel ||
          _cleanSkinUint32(bytes, cursor + 24) == _cleanSkinZip64Sentinel ||
          _cleanSkinUint32(bytes, cursor + 42) == _cleanSkinZip64Sentinel) {
        return false;
      }
      final extraStart = cursor + 46 + nameLength;
      if (extraStart + extraLength > end) return false;
      if (_hasCleanSkinZip64ExtraField(bytes, extraStart, extraLength)) {
        return false;
      }
      cursor = extraStart + extraLength + commentLength;
      if (cursor > end) return false;
    }
    return cursor == end;
  }
  return false;
}

void _recordCleanSkinInflation(int bytes) {
  if (bytes > (WebUIStorage.debugCleanSkinInflationBytesWritten ?? 0)) {
    WebUIStorage.debugCleanSkinInflationBytesWritten = bytes;
  }
}

void _recordCleanSkinParseReads(int bytes) {
  if (bytes > (WebUIStorage.debugCleanSkinParseBytesRead ?? 0)) {
    WebUIStorage.debugCleanSkinParseBytesRead = bytes;
  }
}

final class _ManagedSkinPackage {
  const _ManagedSkinPackage({
    required this.skinId,
    required this.directoryName,
    required this.name,
    required this.path,
    required this.canonicalPath,
    this.description,
    this.version,
  });

  final String skinId;
  final String directoryName;
  final String name;
  final String path;
  final String canonicalPath;
  final String? description;
  final String? version;
}

final class _ManagedSkinInspection {
  const _ManagedSkinInspection.package(_ManagedSkinPackage this.package)
    : status = ManagedSkinLookupStatus.resolved;

  const _ManagedSkinInspection.skipped(this.status) : package = null;

  final ManagedSkinLookupStatus status;
  final _ManagedSkinPackage? package;
}

final class _ManagedSkinSnapshot {
  const _ManagedSkinSnapshot({required this.packages, required this.skipped});

  final Map<String, List<_ManagedSkinPackage>> packages;
  final Map<String, ManagedSkinLookupStatus> skipped;
}

/// Narrow read-only filesystem seam for [WebUIStorage.resolveManagedSelectedSkin].
abstract class ManagedSkinFileAccess {
  /// Names of the subdirectories of [path], including links that resolve to a
  /// directory.
  Future<List<String>> listSubdirectoryNames(String path);

  /// Type of [path]; [followLinks] is false by default so a symbolic link is
  /// reported as a link instead of being traversed.
  Future<FileSystemEntityType> entityType(
    String path, {
    bool followLinks = false,
  });

  /// Textual target of the symbolic link at [path], without traversing it.
  Future<String> linkTarget(String path);

  /// Canonical path of [path], traversing any symbolic links.
  Future<String> canonicalPath(String path);

  /// Text of the file at [path]; a file longer than [maxBytes] throws
  /// [FormatException].
  Future<String> readBoundedText(String path, {required int maxBytes});

  /// Reads one byte of the file at [path] to prove that it is readable.
  Future<void> probeReadableFile(String path);
}

final class SystemManagedSkinFileAccess implements ManagedSkinFileAccess {
  const SystemManagedSkinFileAccess();

  @override
  Future<List<String>> listSubdirectoryNames(String path) async => [
    for (final entity in Directory(path).listSync(followLinks: false))
      if (entity is Directory || entity is Link) p.basename(entity.path),
  ];

  @override
  Future<FileSystemEntityType> entityType(
    String path, {
    bool followLinks = false,
  }) => FileSystemEntity.type(path, followLinks: followLinks);

  @override
  Future<String> linkTarget(String path) async => Link(path).targetSync();

  @override
  Future<String> canonicalPath(String path) async {
    if (await FileSystemEntity.type(path, followLinks: true) ==
        FileSystemEntityType.directory) {
      return Directory(path).resolveSymbolicLinks();
    }
    return File(path).resolveSymbolicLinks();
  }

  @override
  Future<String> readBoundedText(String path, {required int maxBytes}) async {
    final chunks = await File(path).openRead(0, maxBytes + 1).toList();
    final bytes = <int>[for (final chunk in chunks) ...chunk];
    if (bytes.length > maxBytes) {
      throw FormatException('File exceeds $maxBytes bytes', path);
    }
    return utf8.decode(bytes);
  }

  @override
  Future<void> probeReadableFile(String path) async {
    await File(path).openRead(0, 1).toList();
  }
}

bool isManagedSkinIdentifier(String skinId) =>
    isSafePathComponent(skinId) && skinId != WebUIStorage._stagingDirName;

final _githubReleaseSourceUrl = RegExp(
  r'^github_release:([^/\s]+)/([^@/\s]+)(?:@(.+))?$',
);

final _githubBranchSourceUrl = RegExp(
  r'^github_branch:([^/\s]+)/([^@/\s]+)(?:@(.+))?$',
);

final _githubBranchArchiveUrl = RegExp(
  r'^https://github\.com/([^/\s]+)/([^/\s]+)/archive/refs/heads/(.+)\.zip$',
);

const _legacyConfiguredSecondarySkinId = 'Nova-skin';

const String _detachedRecoveryFileName = '.detached_recovery.json';
const int _maxDetachedRecoveryFingerprintBytes = 32 * 1024 * 1024;

final class _SkinDistributionSource {
  const _SkinDistributionSource._({required this.key, required this.label});

  final String key;
  final String label;

  static _SkinDistributionSource forRepository(String repo) {
    final separator = repo.indexOf('/');
    final owner = separator < 0 ? repo : repo.substring(0, separator);
    final name = separator < 0 ? '' : repo.substring(separator + 1);
    return _SkinDistributionSource._(
      key: 'release:${owner.toLowerCase()}/${name.toLowerCase()}',
      label: 'GitHub release repository "$owner/$name"',
    );
  }

  static _SkinDistributionSource? forBranch(String repo, String branch) {
    final separator = repo.indexOf('/');
    if (separator < 0 || branch.isEmpty) return null;
    final owner = repo.substring(0, separator);
    final name = repo.substring(separator + 1);
    if (name.isEmpty) return null;
    return _SkinDistributionSource._(
      key: 'branch:${owner.toLowerCase()}/${name.toLowerCase()}@$branch',
      label: 'GitHub branch "$owner/$name@$branch"',
    );
  }

  static _SkinDistributionSource forUrl(String url) =>
      _SkinDistributionSource._(key: 'url:$url', label: 'URL "$url"');

  static _SkinDistributionSource? identityOf(String? sourceUrl) {
    if (sourceUrl == null || sourceUrl.isEmpty) return null;
    return parse(sourceUrl) ?? forUrl(sourceUrl);
  }

  static _SkinDistributionSource? parse(String? sourceUrl) {
    if (sourceUrl == null) return null;
    final release = _githubReleaseSourceUrl.firstMatch(sourceUrl);
    if (release != null) {
      return forRepository('${release.group(1)}/${release.group(2)}');
    }
    final branch =
        _githubBranchSourceUrl.firstMatch(sourceUrl) ??
        _githubBranchArchiveUrl.firstMatch(sourceUrl);
    if (branch == null) return null;
    return forBranch(
      '${branch.group(1)}/${branch.group(2)}',
      branch.group(3) ?? 'main',
    );
  }
}

typedef _ConfiguredSkinSources = ({
  Set<String> keys,
  Map<String, String> canonicalSkinIds,
});

/// Host-owned installation identity marker inside an installed skin package.
///
/// The host never copies it from an install source and never serves it.
const String skinHostInstallationMarkerFileName = '.rea_installation_id';

enum _InstallationIdentityRead { absent, valid, indeterminate }

class WebUIStorage {
  static final _log = Logger('WebUIStorage');
  static const _stagingDirName = '.webui-install-staging';
  static const _skinManifestNames = ['skin-manifest.json', 'manifest.json'];
  final SettingsController _settingsController;
  final Directory? _webUIDirOverride;
  final ManagedSkinFileAccess _skinFileAccess;
  final AssetBundle _bundledSkinAssets;

  late Directory _webUIDir;
  static const _installationIdFileName = skinHostInstallationMarkerFileName;
  final Map<String, WebUISkin> _installedSkins = {};
  final Map<String, List<String>> _skinPaths = {};
  final Map<String, WebUIReaMetadata> _skinMetadata = {};
  final Set<String> _suspendedPublicationInstallations = {};
  void Function()? publicationInstallationsChanged;
  bool _initialized = false;
  final ValueNotifier<Future<void>?> _updateCheck = ValueNotifier(null);
  Future<RemoteUpdateReport>? _updateCheckReport;
  Future<List<RemoteUpdateItemResult>>? _remoteDownload;
  Future<void>? _downloadRemoteSkinsCheck;
  final Map<String, Future<void>> _distributionSourceLocks = {};
  final Map<String, Future<void>> _skinDestinationLocks = {};

  @visibleForTesting
  void Function(String skinId, bool queued)? skinDestinationQueueObserver;

  @visibleForTesting
  Future<void> Function(File target, String contents)?
  debugInstallationIdWriter;

  @visibleForTesting
  Future<void> Function(File target)? debugInstallationIdRevoker;
  _ConfiguredSkinSources? _configuredSkinSourcesCache;

  final GithubRateLimit _rateLimit;
  final GithubCredentialProvider? credentials;
  final MirrorReleaseResolver _mirrorResolver;

  WebUIStorage(
    this._settingsController, {
    Directory? webUIDir,
    GithubRateLimit? rateLimit,
    this.credentials,
    ManagedSkinFileAccess? skinFileAccess,
    AssetBundle? bundledSkinAssets,
    MirrorReleaseResolver? mirrorResolver,
  }) : _webUIDirOverride = webUIDir,
       _rateLimit = rateLimit ?? GithubRateLimit(),
       _skinFileAccess = skinFileAccess ?? const SystemManagedSkinFileAccess(),
       _bundledSkinAssets = bundledSkinAssets ?? rootBundle,
       _mirrorResolver =
           mirrorResolver ??
           MirrorReleaseResolver(
             logger: (message) {
               _log.info(message);
             },
           );

  Future<http.Response> _getGitHubRelease(String apiUrl) =>
      githubGet(apiUrl, rateLimit: _rateLimit, credentials: credentials);

  ValueListenable<Future<void>?> get updateCheck => _updateCheck;

  @visibleForTesting
  static bool get diagnosticsSkinEnabled => bool.fromEnvironment('diagnostics');

  @visibleForTesting
  static int? debugCleanSkinInflationBytesWritten;

  @visibleForTesting
  static int? debugCleanSkinParseBytesRead;

  @visibleForTesting
  void debugInitWithWebUIDir(Directory dir) {
    _webUIDir = dir;
    if (!_webUIDir.existsSync()) {
      _webUIDir.createSync(recursive: true);
    }
    _initialized = true;
  }

  static List<String> get _bundledAssetPaths =>
      diagnosticsSkinEnabled ? ['assets/ble-reconnect-diagnostics/'] : [];

  List<Map<String, dynamic>>? _remoteWebUISourcesCache;

  Future<List<Map<String, dynamic>>> _getRemoteWebUISources() async {
    if (_remoteWebUISourcesCache != null) return _remoteWebUISourcesCache!;
    try {
      final configString = await rootBundle.loadString('skin_sources.json');
      _remoteWebUISourcesCache = (jsonDecode(configString) as List)
          .cast<Map<String, dynamic>>();
    } catch (e) {
      _log.warning('Failed to load skin_sources.json', e);
      _remoteWebUISourcesCache = [];
    }
    return _remoteWebUISourcesCache!;
  }

  final Set<String> _remoteBundledSkinIds = {};

  final Set<String> _assetSeededSkinIds = {};

  final Set<String> _assetBundledProbeMisses = {};

  final Map<String, String> _detachedRecoveryFingerprints = {};

  Future<void> initialize({bool downloadRemote = true}) async {
    if (_initialized) {
      _log.fine('WebUIStorage already initialized');
      return;
    }

    _webUIDir = _webUIDirOverride ?? Directory(await AppDirectories.webUi);

    if (!_webUIDir.existsSync()) {
      _webUIDir.createSync(recursive: true);
      _log.info('Created web-ui directory: ${_webUIDir.path}');
    }

    await _loadRemoteBundledSkinIds();

    await _loadAssetSeededSkinIds();

    await _loadSkinMetadata();

    await _loadDetachedRecoveryFingerprints();

    await _pruneDetachedRecoveryFingerprints();

    await _reconcileConfiguredSourceBindings();

    await _reconcileLegacyConfiguredSecondaryRemoteBundledMarker();

    await _scanInstalledSkins();

    await _copyBundledSkins();

    await _refreshAssetBundledSkinIds();

    await _scanInstalledSkins();

    if (downloadRemote) {
      try {
        await downloadRemoteSkins();
      } on RemoteUpdateException catch (e, st) {
        _log.warning('Remote skins unavailable during initialization', e, st);
      }
    }

    await _scanInstalledSkins();

    _initialized = true;
    _log.info('WebUIStorage initialized with ${_installedSkins.length} skins');
  }

  List<WebUISkin> get installedSkins => _installedSkins.values.toList();

  /// The active host-owned installation identity per skin caller key.
  ///
  /// The identity lives inside the installed package directory and moves with
  /// it through the staged replace/remove operations. Only skins in their
  /// canonical installed directory with a host metadata record and a readable
  /// identity file are included; missing metadata, detached or local packages
  /// and replacements in progress fail closed by being absent from this map.
  Map<String, String> get publicationInstallations {
    final active = <String, String>{};
    for (final skin in _installedSkins.values) {
      final identity = _publicationInstallationIdForSkin(skin);
      if (identity == null) continue;
      active['skin:${skin.id}'] = identity;
    }
    return active;
  }

  String? publicationInstallationIdForPath(String path) {
    final normalized = p.normalize(path);
    for (final skin in _installedSkins.values) {
      if (p.equals(p.normalize(skin.path), normalized)) {
        return publicationInstallations['skin:${skin.id}'];
      }
    }
    return null;
  }

  String? _publicationInstallationIdForSkin(WebUISkin skin) {
    final skinId = skin.id;
    if (skinId.isEmpty || skinId.trim() != skinId) return null;
    if (_suspendedPublicationInstallations.contains(skinId)) return null;
    if (!_skinMetadata.containsKey(skinId)) return null;
    final normalized = p.normalize(skin.path);
    if (p.basename(normalized) != skinId) return null;
    if (!Directory(normalized).existsSync()) return null;
    return _readInstallationIdSync(normalized);
  }

  /// Gives existing managed installations a host-owned identity the first time
  /// the embedded host needs one (upgrade from an installation without one).
  Future<void> ensurePublicationInstallationIdentities() async {
    final skinIds = _installedSkins.keys.toList();
    var changed = false;
    for (final skinId in skinIds) {
      if (_suspendedPublicationInstallations.contains(skinId)) continue;
      if (!_skinMetadata.containsKey(skinId)) continue;
      final installed = _installedSkins[skinId];
      if (installed == null || installed.id != skinId) continue;
      final normalized = p.normalize(installed.path);
      if (p.basename(normalized) != skinId) continue;
      if (_readInstallationIdSync(normalized) != null) continue;
      final assigned = await _serializeSkinDestination(skinId, () async {
        final skin = _installedSkins[skinId];
        if (skin == null || skin.id != skinId) return false;
        if (_suspendedPublicationInstallations.contains(skinId)) return false;
        if (!_skinMetadata.containsKey(skinId)) return false;
        final directory = Directory(p.normalize(skin.path));
        if (p.basename(directory.path) != skinId) return false;
        if (!directory.existsSync()) return false;
        if (_readInstallationIdSync(directory.path) != null) return false;
        try {
          await _writeInstallationId(directory, _newInstallationId());
          return true;
        } catch (error, stackTrace) {
          _log.warning(
            'Could not persist publication installation identity for '
            '"$skinId"',
            error,
            stackTrace,
          );
          return false;
        }
      });
      if (assigned) changed = true;
    }
    if (changed) _notifyPublicationInstallationsChanged();
  }

  Future<bool> revokePublicationInstallationIdentity({
    required String skinKey,
    required String installationId,
  }) async {
    if (!skinKey.startsWith('skin:') || installationId.isEmpty) return true;
    final skinId = skinKey.substring('skin:'.length);
    if (!isManagedSkinIdentifier(skinId)) return true;
    return _serializeSkinDestination(skinId, () async {
      final skin = _installedSkins[skinId];
      if (skin == null || skin.id != skinId) return true;
      if (!_skinMetadata.containsKey(skinId)) return true;
      final normalized = p.normalize(skin.path);
      if (p.basename(normalized) != skinId) return true;
      if (!Directory(normalized).existsSync()) return true;
      final before = _readInstallationId(normalized);
      if (before.state == _InstallationIdentityRead.indeterminate) return false;
      if (before.id != installationId) return true;
      final wasSuspended = _suspendedPublicationInstallations.contains(skinId);
      if (!wasSuspended) _suspendedPublicationInstallations.add(skinId);
      try {
        await _revokeInstallationIdentity(Directory(normalized));
      } catch (error, stackTrace) {
        _log.warning(
          'Could not revoke publication installation identity for '
          '"$skinId"',
          error,
          stackTrace,
        );
        return false;
      } finally {
        if (!wasSuspended) _suspendedPublicationInstallations.remove(skinId);
        _notifyPublicationInstallationsChanged();
      }
      final after = _readInstallationId(normalized);
      if (after.state == _InstallationIdentityRead.indeterminate) return false;
      return after.id != installationId;
    });
  }

  static String _newInstallationId() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(18, (_) => random.nextInt(256)));
  }

  static final RegExp _installationIdPattern = RegExp(r'^[A-Za-z0-9_-]+$');

  static ({_InstallationIdentityRead state, String? id}) _readInstallationId(
    String directoryPath,
  ) {
    try {
      final file = File(p.join(directoryPath, _installationIdFileName));
      final type = FileSystemEntity.typeSync(file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return (state: _InstallationIdentityRead.absent, id: null);
      }
      if (type != FileSystemEntityType.file) {
        return (state: _InstallationIdentityRead.indeterminate, id: null);
      }
      final value = file.readAsStringSync().trim();
      if (value.isEmpty || value.length > 128) {
        return (state: _InstallationIdentityRead.indeterminate, id: null);
      }
      if (!_installationIdPattern.hasMatch(value)) {
        return (state: _InstallationIdentityRead.indeterminate, id: null);
      }
      return (state: _InstallationIdentityRead.valid, id: value);
    } catch (_) {
      return (state: _InstallationIdentityRead.indeterminate, id: null);
    }
  }

  static String? _readInstallationIdSync(String directoryPath) =>
      _readInstallationId(directoryPath).id;

  Future<void> _writeInstallationId(Directory directory, String id) async {
    final target = File(p.join(directory.path, _installationIdFileName));
    final writer = debugInstallationIdWriter;
    if (writer != null) {
      await writer(target, id);
      return;
    }
    final type = FileSystemEntity.typeSync(target.path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      if (type != FileSystemEntityType.file) {
        throw FileSystemException(
          'Installation identity path is not a regular file',
          target.path,
        );
      }
      await target.delete();
    }
    final temp = File('${target.path}.tmp_${_newInstallationId()}');
    try {
      await temp.writeAsString(id, flush: true);
      await temp.rename(target.path);
    } catch (_) {
      try {
        if (temp.existsSync()) temp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _revokeInstallationIdentity(Directory directory) async {
    final target = File(p.join(directory.path, _installationIdFileName));
    final revoker = debugInstallationIdRevoker;
    if (revoker != null) {
      await revoker(target);
      return;
    }
    final type = FileSystemEntity.typeSync(target.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type == FileSystemEntityType.directory) {
      throw FileSystemException(
        'Installation identity path is not a regular file',
        target.path,
      );
    }
    await target.delete();
  }

  void _notifyPublicationInstallationsChanged() {
    publicationInstallationsChanged?.call();
  }

  WebUISkin? getSkin(String id) => _installedSkins[id];

  Iterable<String> legacySkinPaths(String path) {
    final skin = _installedSkins.values
        .where((skin) => skin.path == path)
        .firstOrNull;
    if (skin == null) return const [];
    return (_skinPaths[skin.id] ?? const <String>[]).reversed.where(
      (candidate) => candidate != path,
    );
  }

  WebUISkin? get defaultSkin {
    final preferredSkinId = _settingsController.defaultSkinId;
    _log.info(
      "selecting preferred skin: $preferredSkinId, in: $_installedSkins",
    );
    if (_installedSkins.containsKey(preferredSkinId)) {
      return _installedSkins[preferredSkinId];
    }

    if (preferredSkinId != 'streamline.js') {
      _log.warning(
        'Preferred skin "$preferredSkinId" not found, falling back to default',
      );
    }

    final streamlineSkin = _installedSkins['streamline.js'];
    if (streamlineSkin != null) {
      return streamlineSkin;
    }

    final bundledSkin = _installedSkins.values
        .where((skin) => skin.isBundled)
        .firstOrNull;

    if (bundledSkin != null) {
      return bundledSkin;
    }

    return _installedSkins.values.firstOrNull;
  }

  Future<void> setDefaultSkin(String skinId) async {
    if (!_installedSkins.containsKey(skinId)) {
      throw Exception('Skin not found: $skinId');
    }

    await _settingsController.setDefaultSkinId(skinId);
    _log.info('Set default skin to: $skinId');
  }

  Future<ManagedSkinLookup> resolveManagedSelectedSkin(
    String skinId, {
    String? runtimePath,
    bool followLinks = true,
  }) async {
    if (!isManagedSkinIdentifier(skinId)) {
      return const ManagedSkinLookup.notManaged(
        ManagedSkinLookupStatus.invalidId,
      );
    }

    final root = _webUIDirOverride ?? (_initialized ? _webUIDir : null);
    if (root == null) {
      return const ManagedSkinLookup.notManaged(
        ManagedSkinLookupStatus.unreadable,
      );
    }

    final rootPath = p.normalize(root.path);
    String? runtimeDirectoryName;
    if (runtimePath != null) {
      final normalizedRuntimePath = p.normalize(p.absolute(runtimePath));
      final runtimeName = p.basename(normalizedRuntimePath);
      if (p.dirname(normalizedRuntimePath) != rootPath ||
          !isManagedSkinIdentifier(runtimeName)) {
        _log.warning(
          'Runtime skin selection is not a managed package directory',
        );
        return const ManagedSkinLookup.notManaged(
          ManagedSkinLookupStatus.escaped,
        );
      }
      runtimeDirectoryName = runtimeName;
    }

    try {
      if (await _skinFileAccess.entityType(rootPath) ==
          FileSystemEntityType.notFound) {
        return const ManagedSkinLookup.notManaged(
          ManagedSkinLookupStatus.missing,
        );
      }
      final String canonicalRoot;
      try {
        canonicalRoot = await _skinFileAccess.canonicalPath(rootPath);
      } on FileSystemException {
        return const ManagedSkinLookup.notManaged(
          ManagedSkinLookupStatus.unreadable,
        );
      }
      if (await _skinFileAccess.entityType(canonicalRoot) !=
          FileSystemEntityType.directory) {
        return const ManagedSkinLookup.notManaged(
          ManagedSkinLookupStatus.missing,
        );
      }
      final snapshot = await _readManagedSkinSelectionSnapshot(
        rootPath,
        canonicalRoot,
        followLinks: followLinks,
      );
      final canonicalFailure = snapshot.skipped[skinId];
      if (canonicalFailure != null) {
        return ManagedSkinLookup.notManaged(canonicalFailure);
      }
      final candidates = snapshot.packages[skinId];
      if (candidates == null || candidates.isEmpty) {
        return ManagedSkinLookup.notManaged(
          snapshot.skipped[skinId] ?? ManagedSkinLookupStatus.missing,
        );
      }
      final selected = _selectCanonicalPackage(candidates);
      if (selected == null) {
        _log.warning('Skin "$skinId" matches competing managed packages');
        return const ManagedSkinLookup.notManaged(
          ManagedSkinLookupStatus.ambiguous,
        );
      }
      if (selected.directoryName != skinId && snapshot.skipped.isNotEmpty) {
        return const ManagedSkinLookup.notManaged(
          ManagedSkinLookupStatus.ambiguous,
        );
      }
      if (runtimeDirectoryName != null) {
        if (runtimeDirectoryName != selected.directoryName) {
          _log.warning(
            'Runtime skin path does not name the selected managed package',
          );
          return const ManagedSkinLookup.notManaged(
            ManagedSkinLookupStatus.ambiguous,
          );
        }
        final runtimeCanonicalPath = await _skinFileAccess.canonicalPath(
          p.join(rootPath, runtimeDirectoryName),
        );
        if (runtimeCanonicalPath != selected.canonicalPath) {
          _log.warning(
            'Runtime skin path escapes the selected managed package',
          );
          return const ManagedSkinLookup.notManaged(
            ManagedSkinLookupStatus.escaped,
          );
        }
      }
      final entryPointStatus = await _entryPointStatus(
        selected.canonicalPath,
        selected.path,
        followLinks: followLinks,
      );
      if (entryPointStatus != null) {
        return ManagedSkinLookup.notManaged(entryPointStatus);
      }
      return ManagedSkinLookup.resolved(
        skinId: selected.skinId,
        directoryName: selected.directoryName,
        canonicalPath: selected.canonicalPath,
      );
    } on FileSystemException catch (e, st) {
      _log.warning('Failed to read managed skin "$skinId"', e, st);
      return const ManagedSkinLookup.notManaged(
        ManagedSkinLookupStatus.unreadable,
      );
    } on FormatException catch (e, st) {
      _log.warning('Failed to decode managed skin "$skinId"', e, st);
      return const ManagedSkinLookup.notManaged(
        ManagedSkinLookupStatus.unreadable,
      );
    }
  }

  Future<_ManagedSkinSnapshot> _readManagedSkinSelectionSnapshot(
    String rootPath,
    String canonicalRoot, {
    required bool followLinks,
  }) async {
    final packages = <String, List<_ManagedSkinPackage>>{};
    final skipped = <String, ManagedSkinLookupStatus>{};
    for (final directoryName in await _skinFileAccess.listSubdirectoryNames(
      rootPath,
    )) {
      if (directoryName == _stagingDirName) continue;
      final directoryPath = p.join(rootPath, directoryName);
      final inspection = await _inspectManagedSkinSelectionPackage(
        directoryPath,
        rootPath,
        canonicalRoot,
        followLinks: followLinks,
      );
      final package = inspection.package;
      if (package == null) {
        skipped[directoryName] = inspection.status;
        _log.fine(
          'Skipping skin package at $directoryPath: ${inspection.status.name}',
        );
        continue;
      }
      (packages[package.skinId] ??= <_ManagedSkinPackage>[]).add(package);
    }
    return _ManagedSkinSnapshot(packages: packages, skipped: skipped);
  }

  Future<_ManagedSkinInspection> _inspectManagedSkinSelectionPackage(
    String directoryPath,
    String rootPath,
    String canonicalRoot, {
    required bool followLinks,
  }) async {
    final String canonicalPath;
    try {
      final rawType = await _skinFileAccess.entityType(directoryPath);
      if (rawType == FileSystemEntityType.notFound) {
        return const _ManagedSkinInspection.skipped(
          ManagedSkinLookupStatus.missing,
        );
      }
      if (rawType == FileSystemEntityType.directory) {
        canonicalPath = await _skinFileAccess.canonicalPath(directoryPath);
      } else if (rawType == FileSystemEntityType.link) {
        if (!followLinks) {
          return const _ManagedSkinInspection.skipped(
            ManagedSkinLookupStatus.escaped,
          );
        }
        if (!await _linkTargetsWithin(directoryPath, [
          rootPath,
          canonicalRoot,
        ])) {
          return const _ManagedSkinInspection.skipped(
            ManagedSkinLookupStatus.escaped,
          );
        }
        canonicalPath = await _skinFileAccess.canonicalPath(directoryPath);
      } else {
        return const _ManagedSkinInspection.skipped(
          ManagedSkinLookupStatus.unreadable,
        );
      }
    } on FileSystemException {
      return const _ManagedSkinInspection.skipped(
        ManagedSkinLookupStatus.unreadable,
      );
    }
    if (p.dirname(canonicalPath) != canonicalRoot ||
        p.basename(canonicalPath) == _stagingDirName) {
      return const _ManagedSkinInspection.skipped(
        ManagedSkinLookupStatus.escaped,
      );
    }

    final Map<String, dynamic>? manifest;
    try {
      manifest = await _readSelectionSkinManifest(
        canonicalPath,
        directoryPath,
        followLinks: followLinks,
      );
    } on FileSystemException {
      return const _ManagedSkinInspection.skipped(
        ManagedSkinLookupStatus.unreadable,
      );
    } on FormatException {
      return const _ManagedSkinInspection.skipped(
        ManagedSkinLookupStatus.unreadable,
      );
    }

    final directoryName = p.basename(canonicalPath);
    final declaredId = manifest?['id'];
    final declaredName = manifest?['name'];
    final description = manifest?['description'];
    final version = manifest?['version'];
    if ((declaredId != null && declaredId is! String) ||
        (declaredName != null && declaredName is! String) ||
        (description != null && description is! String) ||
        (version != null && version is! String)) {
      return const _ManagedSkinInspection.skipped(
        ManagedSkinLookupStatus.unreadable,
      );
    }
    final skinId = (declaredId as String?) ?? directoryName;
    if (!isManagedSkinIdentifier(skinId)) {
      return const _ManagedSkinInspection.skipped(
        ManagedSkinLookupStatus.invalidId,
      );
    }
    return _ManagedSkinInspection.package(
      _ManagedSkinPackage(
        skinId: skinId,
        directoryName: directoryName,
        name: (declaredName as String?) ?? directoryName,
        path: directoryPath,
        canonicalPath: canonicalPath,
        description: description as String?,
        version: version as String?,
      ),
    );
  }

  Future<bool> _linkTargetsWithin(
    String linkPath,
    List<String> containmentRoots,
  ) async {
    var pending = p.normalize(linkPath);
    final visited = <String>{};
    try {
      for (var depth = 0; depth < 32; depth++) {
        final root = containmentRoots
            .where((root) => p.isWithin(root, pending))
            .firstOrNull;
        if (root == null) return false;
        final components = p.split(p.relative(pending, from: root));
        var prefix = root;
        var redirected = false;
        for (var index = 0; index < components.length; index++) {
          prefix = p.join(prefix, components[index]);
          final type = await _skinFileAccess.entityType(prefix);
          if (type == FileSystemEntityType.link) {
            if (!visited.add(prefix)) return false;
            final target = await _skinFileAccess.linkTarget(prefix);
            final resolved = p.normalize(
              p.isAbsolute(target) ? target : p.join(p.dirname(prefix), target),
            );
            if (!containmentRoots.any((root) => p.isWithin(root, resolved))) {
              return false;
            }
            pending = p.joinAll([resolved, ...components.skip(index + 1)]);
            redirected = true;
            break;
          }
          if (index < components.length - 1 &&
              type != FileSystemEntityType.directory) {
            return false;
          }
          if (type == FileSystemEntityType.notFound) return false;
        }
        if (!redirected) return true;
      }
    } on FileSystemException {
      return false;
    }
    return false;
  }

  Future<Map<String, dynamic>?> _readSelectionSkinManifest(
    String canonicalPackagePath,
    String logicalPackagePath, {
    required bool followLinks,
  }) async {
    for (final name in _skinManifestNames) {
      final manifestPath = p.join(canonicalPackagePath, name);
      final rawType = await _skinFileAccess.entityType(manifestPath);
      if (rawType == FileSystemEntityType.notFound) continue;
      final String resolvedPath;
      if (rawType == FileSystemEntityType.file) {
        resolvedPath = manifestPath;
      } else if (rawType == FileSystemEntityType.link) {
        if (!followLinks) {
          throw FileSystemException(
            'Skin manifest is a symbolic link',
            manifestPath,
          );
        }
        if (!await _linkTargetsWithin(manifestPath, [
          canonicalPackagePath,
          logicalPackagePath,
        ])) {
          throw FileSystemException(
            'Skin manifest resolves outside the package',
            manifestPath,
          );
        }
        resolvedPath = await _skinFileAccess.canonicalPath(manifestPath);
      } else {
        throw FileSystemException(
          'Skin manifest is not a regular file',
          manifestPath,
        );
      }
      if (!p.isWithin(canonicalPackagePath, resolvedPath) ||
          await _skinFileAccess.entityType(resolvedPath) !=
              FileSystemEntityType.file) {
        throw FileSystemException(
          'Skin manifest resolves outside the package',
          manifestPath,
        );
      }
      final decoded = jsonDecode(
        await _skinFileAccess.readBoundedText(
          resolvedPath,
          maxBytes: _maxSkinManifestBytes,
        ),
      );
      if (decoded is! Map) {
        throw const FormatException('Skin manifest is not a JSON object');
      }
      return Map<String, dynamic>.from(decoded);
    }
    return null;
  }

  Future<ManagedSkinLookupStatus?> _entryPointStatus(
    String canonicalPackagePath,
    String logicalPackagePath, {
    required bool followLinks,
  }) async {
    final entryPointPath = p.join(canonicalPackagePath, 'index.html');
    final rawType = await _skinFileAccess.entityType(entryPointPath);
    if (rawType == FileSystemEntityType.notFound ||
        rawType == FileSystemEntityType.directory) {
      return ManagedSkinLookupStatus.missing;
    }
    final String resolvedPath;
    try {
      if (rawType == FileSystemEntityType.file) {
        resolvedPath = entryPointPath;
      } else if (rawType == FileSystemEntityType.link) {
        if (!followLinks) return ManagedSkinLookupStatus.unreadable;
        if (!await _linkTargetsWithin(entryPointPath, [
          canonicalPackagePath,
          logicalPackagePath,
        ])) {
          return ManagedSkinLookupStatus.unreadable;
        }
        resolvedPath = await _skinFileAccess.canonicalPath(entryPointPath);
      } else {
        return ManagedSkinLookupStatus.unreadable;
      }
      if (!p.isWithin(canonicalPackagePath, resolvedPath)) {
        return ManagedSkinLookupStatus.unreadable;
      }
      if (await _skinFileAccess.entityType(resolvedPath) !=
          FileSystemEntityType.file) {
        return ManagedSkinLookupStatus.missing;
      }
      await _skinFileAccess.probeReadableFile(resolvedPath);
    } on FileSystemException {
      return ManagedSkinLookupStatus.unreadable;
    }
    return null;
  }

  _ManagedSkinPackage? _selectCanonicalPackage(
    List<_ManagedSkinPackage> packages,
  ) {
    for (final package in packages) {
      if (package.directoryName == package.skinId) return package;
    }
    return packages.length == 1 ? packages.single : null;
  }

  Future<CleanSkinSourceQualification> qualifyCleanBundledSkinSource(
    String skinId, {
    String? runtimePath,
  }) async {
    debugCleanSkinInflationBytesWritten = null;
    debugCleanSkinParseBytesRead = null;
    if (!isManagedSkinIdentifier(skinId)) {
      return const CleanSkinSourceQualification.rejected(
        CleanSkinSourceStatus.invalidSkinId,
      );
    }
    final selection = await resolveManagedSelectedSkin(
      skinId,
      runtimePath: runtimePath,
      followLinks: false,
    );
    final packagePath = selection.canonicalPath;
    if (!selection.isResolved || packagePath == null) {
      return CleanSkinSourceQualification.rejected(
        CleanSkinSourceStatus.skinSelectionRejected,
        selectionStatus: selection.status,
      );
    }

    final Map<String, int> installedSizes;
    try {
      installedSizes = await _readCleanSkinInstalledLayout(packagePath);
    } on _CleanSkinRejected {
      return const CleanSkinSourceQualification.rejected(
        CleanSkinSourceStatus.installedPackageUnsafe,
      );
    } on FileSystemException {
      return const CleanSkinSourceQualification.rejected(
        CleanSkinSourceStatus.installedPackageUnreadable,
      );
    }

    final sourceIds = await _readBundledSkinSourceIds();
    if (sourceIds == null) {
      return const CleanSkinSourceQualification.rejected(
        CleanSkinSourceStatus.bundledManifestUnavailable,
      );
    }

    var sawUnsafe = false;
    var sawUnreadable = false;
    var inspectedBytes = 0;
    _CleanSkinBundledSource? match;
    for (final sourceId in sourceIds) {
      final assetKey = '$_bundledSkinAssetPrefix$sourceId.zip';
      final bytes = await _loadBundledSkinAsset(assetKey);
      if (bytes == null) {
        sawUnreadable = true;
        continue;
      }
      inspectedBytes += bytes.length;
      if (inspectedBytes > _maxCleanSkinSourcesBytes) {
        sawUnsafe = true;
        break;
      }
      if (bytes.length > _maxBundledSkinArchiveBytes) {
        sawUnsafe = true;
        continue;
      }
      final scan = _scanBundledSkinSource(assetKey, bytes, skinId);
      switch (scan.outcome) {
        case _CleanSkinSourceScan.unsafe:
          sawUnsafe = true;
        case _CleanSkinSourceScan.unreadable:
          sawUnreadable = true;
        case _CleanSkinSourceScan.other:
          break;
        case _CleanSkinSourceScan.match:
          if (match != null) {
            return const CleanSkinSourceQualification.rejected(
              CleanSkinSourceStatus.bundledSourceAmbiguous,
            );
          }
          match = scan.source;
      }
    }

    final matched = match;
    if (matched == null) {
      return CleanSkinSourceQualification.rejected(
        sawUnsafe
            ? CleanSkinSourceStatus.bundledSourceUnsafe
            : sawUnreadable
            ? CleanSkinSourceStatus.bundledSourceUnreadable
            : CleanSkinSourceStatus.bundledSourceAbsent,
      );
    }
    if (sawUnsafe) {
      return const CleanSkinSourceQualification.rejected(
        CleanSkinSourceStatus.bundledSourceUnsafe,
      );
    }
    if (sawUnreadable) {
      return const CleanSkinSourceQualification.rejected(
        CleanSkinSourceStatus.bundledSourceUnreadable,
      );
    }

    final mismatch = await _compareCleanSkinPackageContent(
      packagePath,
      installedSizes,
      matched,
    );
    if (mismatch != null) {
      return CleanSkinSourceQualification.rejected(mismatch);
    }
    return CleanSkinSourceQualification.qualified(
      skinId: selection.skinId ?? skinId,
      bundledAssetKey: matched.assetKey,
    );
  }

  Future<CleanSkinSourceAcquisition> acquireCleanBundledSkinSource({
    required String skinId,
    required String bundledAssetKey,
  }) async {
    if (!isManagedSkinIdentifier(skinId)) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.invalidSkinId,
      );
    }
    final sourceId = _cleanSkinSourceIdFromAssetKey(bundledAssetKey);
    if (sourceId == null) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.invalidBundledAssetKey,
      );
    }
    final listedSourceIds = await _readBundledSkinSourceIds();
    if (listedSourceIds == null) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.bundledManifestUnavailable,
      );
    }
    if (!listedSourceIds.contains(sourceId)) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.bundledSourceUnlisted,
      );
    }
    final loaded = await _loadBundledSkinAsset(bundledAssetKey);
    if (loaded == null) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.bundledSourceUnavailable,
      );
    }
    if (loaded.length > _maxBundledSkinArchiveBytes) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
    }
    final snapshot = Uint8List.fromList(loaded);
    final layout = _readCleanSkinArchiveLayout(snapshot);
    if (layout == null) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
    }
    final declaration = _readCleanSkinArchiveDeclaration(layout);
    if (declaration == null) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
    }
    if (declaration != skinId) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.declaredSkinIdMismatch,
      );
    }
    if (!_validateCleanSkinArchiveContent(layout)) {
      return const CleanSkinSourceAcquisition._rejected(
        CleanSkinSourceAcquisitionStatus.bundledSourceUnsafe,
      );
    }
    return CleanSkinSourceAcquisition._acquired(
      skinId: skinId,
      bundledAssetKey: bundledAssetKey,
      ownedArchiveBytes: snapshot,
    );
  }

  Future<Map<String, int>> _readCleanSkinInstalledLayout(
    String rootPath,
  ) async {
    final sizes = <String, int>{};
    final index = _CleanSkinPathIndex();
    var entries = 0;
    var totalBytes = 0;

    Future<void> walk(String directoryPath, String prefix) async {
      await for (final entity in Directory(
        directoryPath,
      ).list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (prefix.isEmpty && name == _installationIdFileName) continue;
        entries += 1;
        if (entries > _maxCleanSkinEntries) throw const _CleanSkinRejected();
        final relativePath = prefix.isEmpty ? name : '$prefix/$name';
        if (!_isCleanSkinRelativePath(relativePath)) {
          throw const _CleanSkinRejected();
        }
        final type = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.directory) {
          if (!index.add(relativePath, _CleanSkinEntryKind.directory)) {
            throw const _CleanSkinRejected();
          }
          await walk(entity.path, relativePath);
          continue;
        }
        if (type != FileSystemEntityType.file) {
          throw const _CleanSkinRejected();
        }
        if (!index.add(relativePath, _CleanSkinEntryKind.file)) {
          throw const _CleanSkinRejected();
        }
        final length = await File(entity.path).length();
        if (length > _maxCleanSkinFileBytes) {
          throw const _CleanSkinRejected();
        }
        totalBytes += length;
        if (totalBytes > _maxCleanSkinPackageBytes) {
          throw const _CleanSkinRejected();
        }
        sizes[relativePath] = length;
      }
    }

    await walk(rootPath, '');
    return sizes;
  }

  Future<void> _requireCleanSkinRegularFile(String path) async {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const _CleanSkinRejected();
    }
  }

  Future<Uint8List> _readCleanSkinInstalledFile(
    String path,
    int expectedSize,
  ) async {
    await _requireCleanSkinRegularFile(path);
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in File(path).openRead(0, expectedSize + 1)) {
      total += chunk.length;
      if (total > expectedSize) throw const _CleanSkinRejected();
      builder.add(chunk);
    }
    if (total != expectedSize) throw const _CleanSkinRejected();
    return builder.takeBytes();
  }

  Future<Uint8List?> _loadBundledSkinAsset(String key) async {
    try {
      final data = await _bundledSkinAssets.load(key);
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } catch (_) {
      return null;
    }
  }

  Future<List<String>?> _readBundledSkinSourceIds() async {
    final bytes = await _loadBundledSkinAsset(_bundledSkinManifestAssetKey);
    if (bytes == null || bytes.length > _maxSkinManifestBytes) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
    if (decoded is! List || decoded.length > _maxBundledSkinSourceCount) {
      return null;
    }
    final sourceIds = <String>[];
    for (final value in decoded) {
      if (value is! String ||
          !isSafePathComponent(value) ||
          sourceIds.contains(value)) {
        return null;
      }
      sourceIds.add(value);
    }
    return sourceIds;
  }

  _CleanSkinSourceScanResult _scanBundledSkinSource(
    String assetKey,
    Uint8List bytes,
    String skinId,
  ) {
    final layout = _readCleanSkinArchiveLayout(bytes);
    if (layout == null) {
      return const _CleanSkinSourceScanResult(_CleanSkinSourceScan.unsafe);
    }
    final declaration = _readCleanSkinArchiveDeclaration(layout);
    if (declaration == null) {
      return const _CleanSkinSourceScanResult(_CleanSkinSourceScan.unreadable);
    }
    if (declaration != skinId) {
      return const _CleanSkinSourceScanResult(_CleanSkinSourceScan.other);
    }
    return _CleanSkinSourceScanResult(
      _CleanSkinSourceScan.match,
      _CleanSkinBundledSource(
        assetKey: assetKey,
        headers: layout.headers,
        sizes: layout.sizes,
      ),
    );
  }

  _CleanSkinArchiveLayout? _readCleanSkinArchiveLayout(Uint8List bytes) {
    if (!_hasBoundedCleanSkinCentralDirectory(bytes)) return null;
    final ZipDirectory directory;
    try {
      directory = ZipDirectory()..read(_BoundedCleanSkinInput(bytes));
    } catch (_) {
      return null;
    }
    final headers = directory.fileHeaders;
    if (headers.isEmpty || headers.length > _maxCleanSkinEntries) return null;
    return _validateCleanSkinArchiveLayout(headers);
  }

  bool _validateCleanSkinArchiveContent(_CleanSkinArchiveLayout layout) {
    try {
      for (final header in layout.headers.values) {
        _readCleanSkinArchiveContent(header);
      }
    } catch (_) {
      return false;
    }
    return true;
  }

  String? _readCleanSkinArchiveDeclaration(_CleanSkinArchiveLayout layout) {
    final candidates = [
      for (final name in layout.headers.keys)
        if (!name.contains('/') && _skinManifestNames.contains(name)) name,
    ];
    if (candidates.length != 1) return null;
    final header = layout.headers[candidates.single];
    if (header == null || header.uncompressedSize > _maxSkinManifestBytes) {
      return null;
    }
    try {
      final decoded = jsonDecode(
        utf8.decode(_readCleanSkinArchiveContent(header)),
      );
      if (decoded is! Map) return null;
      final manifest = Map<String, dynamic>.from(decoded);
      if (invalidSkinManifestField(manifest) != null) return null;
      final id = manifest['id'];
      return id is String ? id : null;
    } catch (_) {
      return null;
    }
  }

  _CleanSkinArchiveLayout? _validateCleanSkinArchiveLayout(
    List<ZipFileHeader> headers,
  ) {
    final kinds = <String, _CleanSkinEntryKind>{};
    final entries = <String, ZipFileHeader>{};
    for (final header in headers) {
      if (header.filename.contains('\\')) return null;
      final kind = _cleanSkinArchiveEntryKind(header);
      if (kind != _CleanSkinEntryKind.file &&
          kind != _CleanSkinEntryKind.directory) {
        return null;
      }
      final name = kind == _CleanSkinEntryKind.directory
          ? _stripCleanSkinTrailingSlashes(header.filename)
          : header.filename;
      if (!_isCleanSkinRelativePath(name) || entries.containsKey(name)) {
        return null;
      }
      kinds[name] = kind;
      entries[name] = header;
    }

    var prefix = '';
    final roots = {for (final name in entries.keys) name.split('/').first};
    if (roots.length == 1) {
      final root = roots.single;
      if (kinds[root] != _CleanSkinEntryKind.file) prefix = '$root/';
    }

    final index = _CleanSkinPathIndex();
    final sizes = <String, int>{};
    final files = <String, ZipFileHeader>{};
    var totalBytes = 0;
    var totalCompressedBytes = 0;
    for (final entry in entries.entries) {
      final kind = kinds[entry.key]!;
      final header = entry.value;
      if (!_hasMatchingCleanSkinLocalHeader(header)) return null;
      if (kind == _CleanSkinEntryKind.directory &&
          (header.uncompressedSize != 0 || header.compressedSize != 0)) {
        return null;
      }
      var name = entry.key;
      if (prefix.isNotEmpty) {
        if (!name.startsWith(prefix)) continue;
        name = name.substring(prefix.length);
      }
      if (!index.add(name, kind)) return null;
      if (kind == _CleanSkinEntryKind.directory) continue;
      if ((header.generalPurposeBitFlag & 0x1) != 0) return null;
      if (header.compressionMethod != ZipFile.zipCompressionStore &&
          header.compressionMethod != ZipFile.zipCompressionDeflate) {
        return null;
      }
      if (header.uncompressedSize > _maxCleanSkinFileBytes) return null;
      totalBytes += header.uncompressedSize;
      totalCompressedBytes += header.compressedSize;
      if (totalBytes > _maxCleanSkinPackageBytes) return null;
      if (totalCompressedBytes > _maxCleanSkinPackageCompressedBytes) {
        return null;
      }
      sizes[name] = header.uncompressedSize;
      files[name] = header;
    }

    final entryPoint = sizes['index.html'];
    if (entryPoint == null || entryPoint == 0) return null;

    return _CleanSkinArchiveLayout(headers: files, sizes: sizes);
  }

  bool _hasMatchingCleanSkinLocalHeader(ZipFileHeader header) {
    final local = header.file;
    if (local == null) return false;
    if ((local.flags & 0x9) != (header.generalPurposeBitFlag & 0x9)) {
      return false;
    }
    if (local.filename != header.filename) return false;
    if (_cleanSkinCompressionCode(local.compressionMethod) !=
        header.compressionMethod) {
      return false;
    }
    if ((header.generalPurposeBitFlag & 0x8) == 0) {
      if (local.crc32 != header.crc32) return false;
    } else if (!cleanSkinDataDescriptorMatchesCentralDirectory(
      (
        crc32: local.crc32,
        compressedSize: local.compressedSize,
        uncompressedSize: local.uncompressedSize,
      ),
      (
        crc32: header.crc32,
        compressedSize: header.compressedSize,
        uncompressedSize: header.uncompressedSize,
      ),
    )) {
      return false;
    }
    return true;
  }

  Future<CleanSkinSourceStatus?> _compareCleanSkinPackageContent(
    String packagePath,
    Map<String, int> installedSizes,
    _CleanSkinBundledSource source,
  ) async {
    if (installedSizes.length != source.sizes.length) {
      return CleanSkinSourceStatus.packageContentMismatch;
    }
    for (final entry in installedSizes.entries) {
      if (source.sizes[entry.key] != entry.value) {
        return CleanSkinSourceStatus.packageContentMismatch;
      }
      final Uint8List installedBytes;
      try {
        installedBytes = await _readCleanSkinInstalledFile(
          p.joinAll([packagePath, ...entry.key.split('/')]),
          entry.value,
        );
      } on _CleanSkinRejected {
        return CleanSkinSourceStatus.installedPackageUnreadable;
      } on FileSystemException {
        return CleanSkinSourceStatus.installedPackageUnreadable;
      }
      final Uint8List archivedBytes;
      try {
        archivedBytes = _readCleanSkinArchiveContent(
          source.headers[entry.key]!,
        );
      } on _CleanSkinRejected {
        return CleanSkinSourceStatus.bundledSourceUnsafe;
      }
      if (!listEquals(installedBytes, archivedBytes)) {
        return CleanSkinSourceStatus.packageContentMismatch;
      }
    }
    return null;
  }

  Future<String> installFromPath(
    String sourcePath, {
    bool overwriteIfExists = true,
  }) async {
    final source = File(sourcePath);
    final sourceDir = Directory(sourcePath);

    String skinId;
    if (source.existsSync() && sourcePath.endsWith('.zip')) {
      skinId = await _installFromZip(
        sourcePath,
        overwriteIfExists: overwriteIfExists,
        manualInstall: true,
      );
    } else if (sourceDir.existsSync()) {
      skinId = await _installFromDirectory(
        sourceDir,
        overwriteIfExists: overwriteIfExists,
        manualInstall: true,
      );
    } else {
      throw Exception('Source does not exist: $sourcePath');
    }

    await _scanInstalledSkins();
    return skinId;
  }

  Future<void> installFromUrl(
    String url, {
    String? sourceIdentifier,
    String? releaseAssetName,
    bool? includePrerelease,
  }) => _installFromUrl(
    url,
    sourceIdentifier: sourceIdentifier,
    releaseAssetName: releaseAssetName,
    includePrerelease: includePrerelease,
    manualInstall: true,
  );

  Future<void> _installFromUrl(
    String url, {
    String? sourceIdentifier,
    String? releaseAssetName,
    bool? includePrerelease,
    bool isReleaseDownload = false,
    bool manualInstall = false,
  }) => _serializeDistributionSource(
    _SkinDistributionSource.parse(sourceIdentifier ?? url),
    () => _downloadAndInstallFromUrl(
      url,
      sourceIdentifier: sourceIdentifier,
      releaseAssetName: releaseAssetName,
      includePrerelease: includePrerelease,
      isReleaseDownload: isReleaseDownload,
      manualInstall: manualInstall,
    ),
  );

  Future<void> _downloadAndInstallFromUrl(
    String url, {
    String? sourceIdentifier,
    String? releaseAssetName,
    bool? includePrerelease,
    bool isReleaseDownload = false,
    bool manualInstall = false,
  }) async {
    _log.info('Downloading WebUI from URL: $url');

    final trackedSource = sourceIdentifier ?? url;
    final distributionSource = _SkinDistributionSource.parse(trackedSource);
    final expectedSkinId = distributionSource == null
        ? null
        : await _resolveDistributionSkinId(distributionSource);

    try {
      final response = isReleaseDownload
          ? await releaseGet(url)
          : await http.get(Uri.parse(url));
      if (response.statusCode != 200) {
        throw remoteHttpError(response.statusCode);
      }
      final etag = response.headers['etag'];
      final lastModified = response.headers['last-modified'];

      final tempDir = await Directory(await AppDirectories.temp)
          .createTemp('webui_install');
      final tempFile = File('${tempDir.path}/skin.zip');
      await tempFile.writeAsBytes(response.bodyBytes);

      String installedSkinId;
      try {
        installedSkinId = await _installFromZip(
          tempFile.path,
          expectedSkinId: expectedSkinId,
          trackedSource: trackedSource,
          manualInstall: manualInstall,
          publishMetadata: (skinId) async {
            _skinMetadata[skinId] = WebUIReaMetadata(
              skinId: skinId,
              sourceUrl: sourceIdentifier ?? url,
              releaseAssetName: releaseAssetName,
              includePrerelease: includePrerelease,
              etag: etag,
              lastModified: lastModified,
              installedVersion: await _installedPackageVersion(skinId),
              installedAt: DateTime.now(),
              lastChecked: DateTime.now(),
            );
            await _saveSkinMetadata();
          },
        );
      } finally {
        await tempDir.delete(recursive: true);
      }

      await _reconcileRemoteBundledClassification(
        installedSkinId,
        sourceIdentifier ?? url,
      );

      await _scanInstalledSkins();

      _log.info('Successfully installed WebUI from URL: $url');
    } catch (e) {
      _log.severe('Failed to install WebUI from URL: $url', e);
      rethrow;
    }
  }

  Future<RemoteUpdateStatus> _installResolvedMirrorRelease(
    MirrorReleaseDescriptor descriptor, {
    bool markAsRemoteBundled = true,
    String? expectedSkinId,
    bool manualInstall = false,
  }) async {
    final sourceIdentifier =
        'github_release:${descriptor.repository}@${descriptor.tag}';
    final distributionSource = _SkinDistributionSource.forRepository(
      descriptor.repository,
    );
    final boundSkinId =
        expectedSkinId ?? await _resolveDistributionSkinId(distributionSource);
    final existingMetadata = boundSkinId == null
        ? null
        : _skinMetadata[boundSkinId];
    final samePackage =
        existingMetadata != null &&
        existingMetadata.sourceUrl == sourceIdentifier &&
        (!manualInstall ||
            existingMetadata.releaseAssetName == descriptor.requestedAsset ||
            (descriptor.requestedAsset == null &&
                existingMetadata.releaseAssetName == descriptor.asset));
    if (samePackage &&
        await _confirmSameSourceCacheHit(
          existingMetadata,
          sourceIdentifier,
          includePrerelease: manualInstall
              ? descriptor.includePrerelease
              : null,
          clearReleaseAssetName:
              manualInstall && descriptor.requestedAsset == null,
        )) {
      _log.info(
        'Release ${descriptor.tag} already installed, skipping download',
      );
      return RemoteUpdateStatus.alreadyCurrent;
    }

    final transfer = await _mirrorResolver.downloadWithSource(descriptor);
    final tempDir = await Directory(await AppDirectories.temp)
        .createTemp('webui_install');
    final tempFile = File('${tempDir.path}/skin.zip');
    try {
      await tempFile.writeAsBytes(transfer.bytes);
      final installedSkinId = await _installFromZip(
        tempFile.path,
        expectedSkinId: boundSkinId,
        trackedSource: sourceIdentifier,
        manualInstall: manualInstall,
        publishMetadata: (skinId) async {
          if (markAsRemoteBundled) {
            _remoteBundledSkinIds.add(skinId);
            await _saveRemoteBundledSkinIds();
          }
          _skinMetadata[skinId] = WebUIReaMetadata(
            skinId: skinId,
            sourceUrl: sourceIdentifier,
            releaseAssetName: descriptor.requestedAsset,
            includePrerelease: descriptor.includePrerelease,
            commitHash: descriptor.tag,
            lastModified: descriptor.publishedAt.toIso8601String(),
            installedVersion: await _installedPackageVersion(skinId),
            installedAt: DateTime.now(),
            lastChecked: DateTime.now(),
          );
          await _saveSkinMetadata();
        },
      );
      await _reconcileRemoteBundledClassification(
        installedSkinId,
        sourceIdentifier,
      );
      await _scanInstalledSkins();
      _log.info(
        'Successfully installed skin from mirror release: $installedSkinId '
        '(${descriptor.tag})',
      );
      return RemoteUpdateStatus.updated;
    } finally {
      await tempDir.delete(recursive: true);
    }
  }

  Future<void> installFromGitHub(String repo, {String branch = 'main'}) async {
    final parts = repo.split('/');
    if (parts.length < 2) {
      throw const UserFacingFormatException(
        'Invalid GitHub repo format. Use: owner/repo',
      );
    }

    final owner = parts[0];
    final repoName = parts[1];
    final branchName = parts.length > 2 ? parts[2] : branch;

    final url =
        'https://github.com/$owner/$repoName/archive/refs/heads/$branchName.zip';
    final sourceIdentifier = 'github_branch:$owner/$repoName@$branchName';

    await _installFromUrlAsRemoteBundled(
      url,
      markAsRemoteBundled: false,
      sourceIdentifier: sourceIdentifier,
      manualInstall: true,
    );
  }

  Future<void> installFromGitHubRelease(
    String repo, {
    String? assetName,
    bool includePrerelease = false,
  }) async {
    final parts = repo.split('/');
    if (parts.length != 2) {
      throw const UserFacingFormatException(
        'Invalid GitHub repo format. Use: owner/repo',
      );
    }

    _log.info('Installing WebUI from GitHub release: $repo');

    try {
      final mirror = await _mirrorResolver.resolve(
        repository: repo,
        sourceKind: 'github_release',
        platform: '',
        channel: includePrerelease ? 'beta' : 'stable',
        asset: assetName,
      );
      if (mirror != null) {
        await _serializeDistributionSource(
          _SkinDistributionSource.forRepository(repo),
          () => _installResolvedMirrorRelease(
            mirror,
            markAsRemoteBundled: false,
            manualInstall: true,
          ),
        );
        return;
      }

      final apiUrl = includePrerelease
          ? 'https://api.github.com/repos/$repo/releases'
          : 'https://api.github.com/repos/$repo/releases/latest';

      final releaseResponse = await _getGitHubRelease(apiUrl);

      final dynamic releaseData = includePrerelease
          ? (jsonDecode(releaseResponse.body) as List).first
          : jsonDecode(releaseResponse.body);

      final releaseTag = releaseData['tag_name'] as String;
      final releaseName = releaseData['name'] as String;
      final assets = releaseData['assets'] as List;

      _log.info('Found release: $releaseName ($releaseTag)');

      dynamic targetAsset;
      if (assetName != null) {
        targetAsset = assets.firstWhere(
          (asset) => asset['name'] == assetName,
          orElse: () =>
              throw UserFacingFormatException('Asset not found: $assetName'),
        );
      } else {
        targetAsset = assets.firstWhere(
          (asset) => (asset['name'] as String).endsWith('.zip'),
          orElse: () => throw const UserFacingFormatException(
            'No .zip asset found in release',
          ),
        );
      }

      final downloadUrl = targetAsset['browser_download_url'] as String;

      _log.info('Downloading asset: ${targetAsset['name']}');

      await _installFromUrl(
        downloadUrl,
        sourceIdentifier: 'github_release:$repo@$releaseTag',
        releaseAssetName: assetName,
        includePrerelease: includePrerelease,
        isReleaseDownload: true,
        manualInstall: true,
      );

      _log.info(
        'Successfully installed WebUI from GitHub release: $releaseTag',
      );
    } catch (e) {
      _log.severe('Failed to install WebUI from GitHub release: $repo', e);
      rethrow;
    }
  }

  Future<void> downloadRemoteSkins() =>
      _downloadRemoteSkinsCheck ??= _downloadRemoteSkins().whenComplete(
        () => _downloadRemoteSkinsCheck = null,
      );

  Future<void> _downloadRemoteSkins() async {
    final results = await checkRemoteBundledSkins();
    final failures = [
      for (final result in results)
        if (result.isFailure)
          (item: result.item, error: result.error as Object),
    ];
    if (failures.isNotEmpty) {
      throw RemoteUpdateException(
        attemptedCount: results.length,
        failures: failures,
      );
    }
  }

  Future<List<RemoteUpdateItemResult>> checkRemoteBundledSkins() =>
      _remoteDownload ??= _checkRemoteBundledSkins().whenComplete(
        () => _remoteDownload = null,
      );

  Future<List<RemoteUpdateItemResult>> _checkRemoteBundledSkins() async {
    final sources = await _getRemoteWebUISources();
    final results = <RemoteUpdateItemResult>[];
    for (final sourceConfig in sources) {
      final item = '${sourceConfig['repo'] ?? sourceConfig['url']}';
      try {
        final type = sourceConfig['type'] as String;

        switch (type) {
          case 'github_release':
            final repo = sourceConfig['repo'] as String;
            final asset = sourceConfig['asset'] as String?;
            final prerelease = sourceConfig['prerelease'] as bool? ?? false;

            _log.info(
              'Downloading remote bundled skin from GitHub release: $repo',
            );
            results.add(
              RemoteUpdateItemResult(
                item: item,
                status: await _installFromGitHubRelease(
                  repo,
                  asset,
                  prerelease,
                ),
              ),
            );
            break;

          case 'github_branch':
            final repo = sourceConfig['repo'] as String;
            final branch = sourceConfig['branch'] as String? ?? 'main';
            final url =
                'https://github.com/$repo/archive/refs/heads/$branch.zip';

            _log.info(
              'Downloading remote bundled skin from GitHub branch: $repo/$branch',
            );
            results.add(
              RemoteUpdateItemResult(
                item: item,
                status: await _installFromUrlAsRemoteBundled(url),
              ),
            );
            break;

          case 'url':
            final url = sourceConfig['url'] as String;

            _log.info('Downloading remote bundled skin from URL: $url');
            results.add(
              RemoteUpdateItemResult(
                item: item,
                status: await _installFromUrlAsRemoteBundled(url),
              ),
            );
            break;

          default:
            _log.warning('Unknown remote source type: $type');
            results.add(
              RemoteUpdateItemResult(
                item: sourceConfig['repo'] ?? sourceConfig['url'] ?? type,
                status: RemoteUpdateStatus.failed,
                error: FormatException('Unknown remote source type: $type'),
              ),
            );
        }
      } catch (e, st) {
        results.add(
          RemoteUpdateItemResult(
            item: item,
            status: RemoteUpdateStatus.failed,
            error: e,
          ),
        );
        _log.warning(
          'Failed to download remote skin from $sourceConfig',
          e,
          st,
        );
      }
    }
    return results;
  }

  Future<void> downloadRemoteSkinsAndRescan() async {
    try {
      await downloadRemoteSkins();
    } finally {
      await _scanInstalledSkins();
    }
  }

  Future<void> updateAllSkins() async {
    final report = await checkForSkinUpdates();
    if (report.hasFailures) {
      throw RemoteUpdateException(
        attemptedCount: report.results.length,
        failures: report.failures,
      );
    }
  }

  Future<RemoteUpdateReport> checkForSkinUpdates() {
    final existing = _updateCheckReport;
    if (existing != null) return existing;
    final report = _runSkinUpdates().whenComplete(() {
      _updateCheckReport = null;
      _updateCheck.value = null;
    });
    _updateCheckReport = report;
    _updateCheck.value = report.then<void>((_) {}).catchError((Object _) {});
    return report;
  }

  Future<RemoteUpdateReport> _runSkinUpdates() async {
    _log.info('Starting update check for all skins');
    final results = <RemoteUpdateItemResult>[
      ...await checkRemoteBundledSkins(),
      ...await _checkUserSkins(),
    ];
    await _scanInstalledSkins();
    _log.info('Finished update check for all skins');
    return RemoteUpdateReport(results);
  }

  Future<List<RemoteUpdateItemResult>> _checkUserSkins() async {
    final results = <RemoteUpdateItemResult>[];
    final userSkins = _skinMetadata.entries
        .where(
          (entry) =>
              entry.value.sourceUrl != null &&
              !_remoteBundledSkinIds.contains(entry.key),
        )
        .toList();

    for (final entry in userSkins) {
      final skinId = entry.key;
      final sourceUrl = entry.value.sourceUrl!;
      if (!sourceUrl.startsWith('github_release:') &&
          !sourceUrl.startsWith('github_branch:') &&
          !sourceUrl.startsWith('http')) {
        _log.fine(
          'Skipping skin "$skinId" with unsupported source type: $sourceUrl',
        );
        continue;
      }

      try {
        if (sourceUrl.startsWith('github_release:')) {
          final withoutPrefix = sourceUrl.substring('github_release:'.length);
          final atIndex = withoutPrefix.indexOf('@');
          final repo = atIndex >= 0
              ? withoutPrefix.substring(0, atIndex)
              : withoutPrefix;

          _log.info(
            'Updating user-installed skin "$skinId" from GitHub release: $repo',
          );
          results.add(
            RemoteUpdateItemResult(
              item: skinId,
              status: await _installFromGitHubRelease(
                repo,
                entry.value.releaseAssetName,
                entry.value.includePrerelease ?? false,
                markAsRemoteBundled: false,
                expectedSkinId: skinId,
              ),
            ),
          );
        } else if (sourceUrl.startsWith('github_branch:')) {
          final withoutPrefix = sourceUrl.substring('github_branch:'.length);
          final atIndex = withoutPrefix.indexOf('@');
          final repo = atIndex >= 0
              ? withoutPrefix.substring(0, atIndex)
              : withoutPrefix;
          final branch = atIndex >= 0
              ? withoutPrefix.substring(atIndex + 1)
              : 'main';

          _log.info(
            'Updating user-installed skin "$skinId" from GitHub branch: '
            '$repo@$branch',
          );
          final url = 'https://github.com/$repo/archive/refs/heads/$branch.zip';
          results.add(
            RemoteUpdateItemResult(
              item: skinId,
              status: await _installFromUrlAsRemoteBundled(
                url,
                markAsRemoteBundled: false,
                sourceIdentifier: 'github_branch:$repo@$branch',
                expectedSkinId: skinId,
              ),
            ),
          );
        } else {
          _log.info(
            'Updating user-installed skin "$skinId" from URL: $sourceUrl',
          );
          results.add(
            RemoteUpdateItemResult(
              item: skinId,
              status: await _installFromUrlAsRemoteBundled(
                sourceUrl,
                markAsRemoteBundled: false,
                expectedSkinId: skinId,
              ),
            ),
          );
        }
      } catch (e, st) {
        results.add(
          RemoteUpdateItemResult(
            item: skinId,
            status: RemoteUpdateStatus.failed,
            error: e,
          ),
        );
        _log.warning('Failed to update skin "$skinId" from $sourceUrl', e, st);
      }
    }

    return results;
  }

  Future<RemoteUpdateStatus> _installFromGitHubRelease(
    String repo,
    String? assetName,
    bool includePrerelease, {
    bool markAsRemoteBundled = true,
    String? expectedSkinId,
  }) => _serializeDistributionSource(
    _SkinDistributionSource.forRepository(repo),
    () => _downloadAndInstallFromGitHubRelease(
      repo,
      assetName,
      includePrerelease,
      markAsRemoteBundled: markAsRemoteBundled,
      expectedSkinId: expectedSkinId,
    ),
  );

  Future<RemoteUpdateStatus> _downloadAndInstallFromGitHubRelease(
    String repo,
    String? assetName,
    bool includePrerelease, {
    bool markAsRemoteBundled = true,
    String? expectedSkinId,
  }) async {
    try {
      final distributionSource = _SkinDistributionSource.forRepository(repo);
      final boundSkinId = await _resolveDistributionSkinId(
        distributionSource,
        expectedSkinId: expectedSkinId,
      );
      if (expectedSkinId != null && boundSkinId == expectedSkinId) {
        final currentMetadata = _skinMetadata[boundSkinId];
        final currentSource = _SkinDistributionSource.parse(
          currentMetadata?.sourceUrl,
        );
        if (currentSource?.key == distributionSource.key) {
          assetName = currentMetadata?.releaseAssetName;
          includePrerelease = currentMetadata?.includePrerelease ?? false;
        }
      }
      final mirror = await _mirrorResolver.resolve(
        repository: repo,
        sourceKind: 'github_release',
        platform: '',
        channel: includePrerelease ? 'beta' : 'stable',
        asset: assetName,
      );
      if (mirror != null) {
        return await _installResolvedMirrorRelease(
          mirror,
          markAsRemoteBundled: markAsRemoteBundled,
          expectedSkinId: boundSkinId,
        );
      }

      final apiUrl = includePrerelease
          ? 'https://api.github.com/repos/$repo/releases'
          : 'https://api.github.com/repos/$repo/releases/latest';

      _log.fine('Fetching GitHub release info from: $apiUrl');

      final releaseResponse = await _getGitHubRelease(apiUrl);

      final dynamic releaseData = includePrerelease
          ? (jsonDecode(releaseResponse.body) as List).first
          : jsonDecode(releaseResponse.body);

      final releaseTag = releaseData['tag_name'] as String;
      final releaseName = releaseData['name'] as String;
      final publishedAt = releaseData['published_at'] as String;
      final assets = releaseData['assets'] as List;

      _log.info(
        'Found release: $releaseName ($releaseTag) published at $publishedAt',
      );

      dynamic targetAsset;
      if (assetName != null) {
        targetAsset = assets.firstWhere(
          (asset) => asset['name'] == assetName,
          orElse: () =>
              throw UserFacingFormatException('Asset not found: $assetName'),
        );
      } else {
        targetAsset = assets.firstWhere(
          (asset) => (asset['name'] as String).endsWith('.zip'),
          orElse: () => throw const UserFacingFormatException(
            'No .zip asset found in release',
          ),
        );
      }

      final downloadUrl = targetAsset['browser_download_url'] as String;
      final assetSize = targetAsset['size'] as int;

      _log.info(
        'Downloading asset: ${targetAsset['name']} (${(assetSize / 1024 / 1024).toStringAsFixed(2)} MB)',
      );

      final sourceIdentifier = 'github_release:$repo@$releaseTag';
      final existingMetadata = boundSkinId == null
          ? null
          : _skinMetadata[boundSkinId];

      if (existingMetadata != null &&
          existingMetadata.sourceUrl == sourceIdentifier) {
        if (await _confirmSameSourceCacheHit(
          existingMetadata,
          sourceIdentifier,
        )) {
          _log.info('Release $releaseTag already installed, skipping download');
          return RemoteUpdateStatus.alreadyCurrent;
        }
        _log.info(
          'Installed package for "${existingMetadata.skinId}" is missing, '
          'incomplete or does not match $sourceIdentifier; reinstalling',
        );
      }

      final assetResponse = await releaseGet(downloadUrl);
      if (assetResponse.statusCode != 200) {
        throw remoteHttpError(assetResponse.statusCode);
      }

      final tempDir = await Directory(await AppDirectories.temp)
          .createTemp('webui_install');
      final tempFile = File('${tempDir.path}/skin.zip');
      await tempFile.writeAsBytes(assetResponse.bodyBytes);

      String installedSkinId;
      try {
        installedSkinId = await _installFromZip(
          tempFile.path,
          expectedSkinId: boundSkinId,
          trackedSource: sourceIdentifier,
          publishMetadata: (skinId) async {
            if (markAsRemoteBundled) {
              _remoteBundledSkinIds.add(skinId);
              await _saveRemoteBundledSkinIds();
            }

            _skinMetadata[skinId] = WebUIReaMetadata(
              skinId: skinId,
              sourceUrl: sourceIdentifier,
              commitHash: releaseTag,
              releaseAssetName: assetName,
              includePrerelease: includePrerelease,
              etag: null,
              lastModified: publishedAt,
              installedVersion: await _installedPackageVersion(skinId),
              installedAt: DateTime.now(),
              lastChecked: DateTime.now(),
            );
            await _saveSkinMetadata();
          },
        );
      } finally {
        await tempDir.delete(recursive: true);
      }

      _log.info(
        'Successfully installed skin from GitHub release: $installedSkinId ($releaseTag)',
      );

      await _scanInstalledSkins();
      return RemoteUpdateStatus.updated;
    } catch (e, st) {
      _log.severe('Failed to install from GitHub release: $repo', e, st);
      rethrow;
    }
  }

  static const _skinDistributionAdvice =
      'A GitHub release repository can provide one skin, and a GitHub branch '
      'one skin per branch. Remove the extra skin and install it again from '
      'its own repository or branch.';

  Future<List<String>> _skinDistributionBindings(
    _SkinDistributionSource source,
  ) async {
    final candidates = <String>[
      for (final entry in _skinMetadata.entries)
        if (isManagedSkinIdentifier(entry.key) &&
            _SkinDistributionSource.parse(entry.value.sourceUrl)?.key ==
                source.key)
          entry.key,
    ];
    if (candidates.isEmpty) return const [];
    final installed = await _installedDistributionSkinIds(candidates);
    return [
      for (final skinId in candidates)
        if (installed.contains(skinId)) skinId,
    ]..sort();
  }

  Future<Set<String>> _installedDistributionSkinIds(
    List<String> skinIds,
  ) async {
    final root = _webUIDirOverride ?? (_initialized ? _webUIDir : null);
    if (root == null) return skinIds.toSet();
    final rootPath = p.normalize(root.path);
    try {
      if (await _skinFileAccess.entityType(rootPath) ==
          FileSystemEntityType.notFound) {
        return const {};
      }
      final canonicalRoot = await _skinFileAccess.canonicalPath(rootPath);
      if (await _skinFileAccess.entityType(canonicalRoot) !=
          FileSystemEntityType.directory) {
        return const {};
      }
      final snapshot = await _readManagedSkinSelectionSnapshot(
        rootPath,
        canonicalRoot,
        followLinks: true,
      );
      final unresolvedIdentity = snapshot.skipped.values.any(
        (status) => status != ManagedSkinLookupStatus.missing,
      );
      return {
        for (final skinId in skinIds)
          if ((snapshot.packages[skinId]?.isNotEmpty ?? false) ||
              snapshot.skipped.containsKey(skinId) ||
              unresolvedIdentity)
            skinId,
      };
    } on FileSystemException catch (e, st) {
      _log.warning(
        'Failed to inspect installed skins for source bindings',
        e,
        st,
      );
      return skinIds.toSet();
    } on FormatException catch (e, st) {
      _log.warning(
        'Failed to decode installed skins for source bindings',
        e,
        st,
      );
      return skinIds.toSet();
    }
  }

  Future<_ManagedSkinPackage?> _installedPackage(String skinId) async {
    if (!isManagedSkinIdentifier(skinId)) return null;
    final rootPath = p.normalize(_webUIDir.path);
    try {
      if (await _skinFileAccess.entityType(rootPath) !=
          FileSystemEntityType.directory) {
        return null;
      }
      final canonicalRoot = await _skinFileAccess.canonicalPath(rootPath);
      final snapshot = await _readManagedSkinSelectionSnapshot(
        rootPath,
        canonicalRoot,
        followLinks: true,
      );
      final package = _selectCanonicalPackage(
        snapshot.packages[skinId] ?? const [],
      );
      if (package == null || package.skinId != skinId) return null;
      final entryPointStatus = await _entryPointStatus(
        package.canonicalPath,
        package.path,
        followLinks: true,
      );
      if (entryPointStatus != null) return null;
      return package;
    } on FileSystemException catch (e, st) {
      _log.warning('Failed to inspect installed package "$skinId"', e, st);
      return null;
    } on FormatException catch (e, st) {
      _log.warning('Failed to decode installed package "$skinId"', e, st);
      return null;
    }
  }

  Future<bool> _installedPackageConfirmsSource(
    WebUIReaMetadata metadata,
  ) async {
    final installedVersion = metadata.installedVersion;
    if (installedVersion == null) return false;
    final package = await _installedPackage(metadata.skinId);
    if (package == null) return false;
    try {
      final manifest = await _readSelectionSkinManifest(
        package.canonicalPath,
        package.path,
        followLinks: true,
      );
      if (manifest == null) return false;
      return manifest['id'] == metadata.skinId &&
          manifest['version'] == installedVersion;
    } on FileSystemException catch (e, st) {
      _log.warning(
        'Failed to read the manifest of installed package "${metadata.skinId}"',
        e,
        st,
      );
      return false;
    } on FormatException catch (e, st) {
      _log.warning(
        'Failed to decode the manifest of installed package "${metadata.skinId}"',
        e,
        st,
      );
      return false;
    }
  }

  Future<String?> _installedPackageVersion(String skinId) async =>
      (await _installedPackage(skinId))?.version;

  Future<String?> _resolveDistributionSkinId(
    _SkinDistributionSource source, {
    String? expectedSkinId,
  }) async {
    final boundSkinIds = await _skinDistributionBindings(source);
    final canonicalSkinId =
        (await _configuredSkinSources()).canonicalSkinIds[source.key];
    if (canonicalSkinId != null) {
      if (boundSkinIds.any((skinId) => skinId != canonicalSkinId) ||
          (expectedSkinId != null && expectedSkinId != canonicalSkinId)) {
        final conflictingSkinIds = <String>{canonicalSkinId, ...boundSkinIds};
        if (expectedSkinId != null) conflictingSkinIds.add(expectedSkinId);
        throw _skinDistributionConflict(
          source,
          conflictingSkinIds.toList()..sort(),
        );
      }
      return canonicalSkinId;
    }
    if (expectedSkinId != null) {
      if (boundSkinIds.any((skinId) => skinId != expectedSkinId)) {
        throw _skinDistributionConflict(source, boundSkinIds);
      }
      return expectedSkinId;
    }
    if (boundSkinIds.length > 1) {
      throw _skinDistributionConflict(source, boundSkinIds);
    }
    return boundSkinIds.isEmpty ? null : boundSkinIds.single;
  }

  String? _sourceConfigIdentifier(Map<String, dynamic> config) {
    switch (config['type']) {
      case 'github_release':
        final repo = config['repo'];
        return repo is String ? 'github_release:$repo' : null;
      case 'github_branch':
        final repo = config['repo'];
        if (repo is! String) return null;
        final branch = config['branch'];
        return 'github_branch:$repo@${branch is String ? branch : 'main'}';
    }
    final url = config['url'];
    return url is String ? url : null;
  }

  Future<_ConfiguredSkinSources> _configuredSkinSources() async {
    final cached = _configuredSkinSourcesCache;
    if (cached != null) return cached;
    final keys = <String>{};
    final canonicalSkinIds = <String, String>{};
    for (final config in await _getRemoteWebUISources()) {
      final source = _SkinDistributionSource.parse(
        _sourceConfigIdentifier(config),
      );
      if (source == null) continue;
      keys.add(source.key);
      final skinId = config['skinId'];
      if (skinId is String && isManagedSkinIdentifier(skinId)) {
        canonicalSkinIds[source.key] = skinId;
      }
    }
    return _configuredSkinSourcesCache = (
      keys: keys,
      canonicalSkinIds: canonicalSkinIds,
    );
  }

  Future<void> _reconcileConfiguredSourceBindings() async {
    final canonicalSkinIds = (await _configuredSkinSources()).canonicalSkinIds;
    if (canonicalSkinIds.isEmpty) return;
    final detachedSkinIds = <String>[];
    var transferred = false;
    for (final entry in _skinMetadata.entries.toList()) {
      final url = entry.value.sourceUrl;
      var key = _SkinDistributionSource.parse(url)?.key;
      const passione = 'decentespresso/passione';
      if (key == 'release:tadelv/passione' &&
          canonicalSkinIds['release:$passione'] == 'passione') {
        key = 'release:$passione';
        if (entry.key == 'passione') {
          final suffix = url!.substring(
            'github_release:tadelv/passione'.length,
          );
          _skinMetadata[entry.key] = entry.value.copyWith(
            sourceUrl: 'github_release:$passione$suffix',
          );
          transferred = true;
        }
      }
      final canonicalSkinId = canonicalSkinIds[key];
      if (canonicalSkinId == null || entry.key == canonicalSkinId) continue;
      await _recordDetachedRecovery(entry.key);
      _skinMetadata.remove(entry.key);
      detachedSkinIds.add(entry.key);
    }
    if (detachedSkinIds.isEmpty && !transferred) return;
    detachedSkinIds.sort();
    final clearedRemoteBundled = [
      for (final skinId in detachedSkinIds)
        if (_remoteBundledSkinIds.remove(skinId)) skinId,
    ];
    if (clearedRemoteBundled.isNotEmpty) await _saveRemoteBundledSkinIds();
    await _saveSkinMetadata();
    if (detachedSkinIds.isEmpty) return;
    _log.info(
      'Detached legacy source bindings $detachedSkinIds; their files stay as '
      'locally installed skins',
    );
  }

  Future<void> _reconcileLegacyConfiguredSecondaryRemoteBundledMarker() async {
    const skinId = _legacyConfiguredSecondarySkinId;
    if (!_remoteBundledSkinIds.contains(skinId)) return;
    final sourceUrl = _skinMetadata[skinId]?.sourceUrl;
    if (sourceUrl == null) return;
    if (_SkinDistributionSource.parse(sourceUrl) == null) return;
    await _reconcileRemoteBundledClassification(skinId, sourceUrl);
  }

  Future<void> _reconcileRemoteBundledClassification(
    String skinId,
    String sourceUrl,
  ) async {
    if (!_remoteBundledSkinIds.contains(skinId)) return;
    final sourceKey = _SkinDistributionSource.parse(sourceUrl)?.key;
    final configuredKeys = (await _configuredSkinSources()).keys;
    if (sourceKey != null && configuredKeys.contains(sourceKey)) return;
    _remoteBundledSkinIds.remove(skinId);
    await _saveRemoteBundledSkinIds();
    _log.info(
      'Skin "$skinId" installed from $sourceUrl is no longer remotely '
      'bundled',
    );
  }

  UserFacingFormatException _skinDistributionConflict(
    _SkinDistributionSource source,
    List<String> skinIds,
  ) {
    final ids = skinIds.map((skinId) => '"$skinId"').join(', ');
    return UserFacingFormatException(
      '${source.label} is already the source of more than one installed skin '
      '($ids), so an update cannot be matched to one skin. '
      '$_skinDistributionAdvice',
    );
  }

  UserFacingFormatException _skinDistributionSkinIdMismatch(
    _SkinDistributionSource source,
    String expectedSkinId,
    String receivedSkinId,
  ) {
    return UserFacingFormatException(
      '${source.label} provides the installed skin "$expectedSkinId", but '
      'the downloaded package declares a different skin id '
      '("$receivedSkinId"). $_skinDistributionAdvice',
    );
  }

  Future<T> _serializeDistributionSource<T>(
    _SkinDistributionSource? source,
    Future<T> Function() action,
  ) {
    if (source == null) return action();
    final key = source.key;
    final previous = _distributionSourceLocks[key];
    final released = Completer<void>();
    _distributionSourceLocks[key] = released.future;
    return _awaitDistributionSource(key, previous, released, action);
  }

  Future<T> _serializeSkinDestination<T>(
    String skinId,
    Future<T> Function() action,
  ) {
    final previous = _skinDestinationLocks[skinId];
    final released = Completer<void>();
    _skinDestinationLocks[skinId] = released.future;
    skinDestinationQueueObserver?.call(skinId, previous != null);
    return _awaitSkinDestination(skinId, previous, released, action);
  }

  Future<T> _awaitSkinDestination<T>(
    String skinId,
    Future<void>? previous,
    Completer<void> released,
    Future<T> Function() action,
  ) async {
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      released.complete();
      if (identical(_skinDestinationLocks[skinId], released.future)) {
        _skinDestinationLocks.remove(skinId);
      }
    }
  }

  Future<void> _assertNoCrossSourceReplacement(
    String skinId, {
    required String? trackedSource,
    required bool manualInstall,
  }) async {
    final incoming = _SkinDistributionSource.identityOf(trackedSource);
    final recorded = _skinMetadata[skinId];
    final installed = _SkinDistributionSource.identityOf(recorded?.sourceUrl);

    if (await _isBundledSkinWithAssetEvidence(skinId)) {
      final canonicalAsset =
          recorded == null &&
          await _isConfiguredPublisherOfBundledAsset(skinId, incoming);
      if (incoming != null &&
          (installed?.key == incoming.key || canonicalAsset)) {
        return;
      }
      throw _skinCrossSourceConflict(
        skinId,
        incoming,
        existing: installed?.label ?? 'the bundled skins shipped with the app',
        advice: incoming == null
            ? 'the bundled skin cannot be replaced by a local package.'
            : 'bundled skins cannot be replaced by another source.',
      );
    }

    if (recorded != null) {
      if (incoming == null) {
        if (installed == null) return;
        throw _skinCrossSourceConflict(
          skinId,
          null,
          existing: installed.label,
          advice: 'remove the installed skin to install a local package.',
        );
      }
      if (installed?.key == incoming.key) return;
      throw _skinCrossSourceConflict(
        skinId,
        incoming,
        existing: installed?.label ?? 'another source',
        advice: 'remove the installed skin to install the other source.',
      );
    }

    if (incoming == null || !_skinHasInstalledPackage(skinId)) return;

    if (manualInstall && await _matchesDetachedRecovery(skinId)) return;

    throw _skinCrossSourceConflict(
      skinId,
      incoming,
      existing: 'a local package that this app does not track',
      advice: 'remove the local package to install this source.',
    );
  }

  Future<bool> _isConfiguredPublisherOfBundledAsset(
    String skinId,
    _SkinDistributionSource? source,
  ) async {
    if (source == null) return false;
    final canonicalSkinIds = (await _configuredSkinSources()).canonicalSkinIds;
    if (canonicalSkinIds[source.key] != skinId) return false;
    return _assetSeededSkinIds.contains(skinId) ||
        await _bundledAssetMatchesInstalledPackage(skinId);
  }

  bool _skinHasInstalledPackage(String skinId) {
    if (!isManagedSkinIdentifier(skinId)) return false;
    final directory = Directory('${_webUIDir.path}/$skinId');
    if (directory.existsSync() && directory.listSync().isNotEmpty) return true;
    final installedPath = _installedSkins[skinId]?.path;
    if (installedPath == null) return false;
    if (p.normalize(installedPath) == p.normalize(directory.path)) return false;
    final installedDirectory = Directory(installedPath);
    return installedDirectory.existsSync() &&
        installedDirectory.listSync().isNotEmpty;
  }

  bool _skinDirectoryHasInstalledFiles(String skinId) {
    if (!isManagedSkinIdentifier(skinId)) return false;
    final directory = Directory('${_webUIDir.path}/$skinId');
    return directory.existsSync() && directory.listSync().isNotEmpty;
  }

  bool _skinIdOccupiedOutsideCanonicalDirectory(String skinId) {
    if (!isManagedSkinIdentifier(skinId)) return false;
    final skinPaths = _skinPaths[skinId];
    if (skinPaths != null &&
        skinPaths.any((path) => p.basename(path) != skinId)) {
      return true;
    }
    final installedPath = _installedSkins[skinId]?.path;
    return installedPath != null && p.basename(installedPath) != skinId;
  }

  Future<bool> _confirmSameSourceCacheHit(
    WebUIReaMetadata metadata,
    String trackedSource, {
    bool? includePrerelease,
    bool clearReleaseAssetName = false,
  }) => _serializeSkinDestination(metadata.skinId, () async {
    final current = _skinMetadata[metadata.skinId];
    if (current == null || current.sourceUrl != metadata.sourceUrl) {
      return false;
    }
    await _assertNoCrossSourceReplacement(
      current.skinId,
      trackedSource: trackedSource,
      manualInstall: false,
    );
    if (!await _installedPackageConfirmsSource(current)) return false;
    _skinMetadata[current.skinId] = current.copyWith(
      includePrerelease: includePrerelease,
      lastChecked: DateTime.now(),
      clearReleaseAssetName: clearReleaseAssetName,
    );
    await _saveSkinMetadata();
    return true;
  });

  UserFacingFormatException _skinCrossSourceConflict(
    String skinId,
    _SkinDistributionSource? incoming, {
    required String existing,
    required String advice,
  }) {
    final rejected = incoming == null
        ? 'the local skin package was rejected'
        : '${incoming.label} was rejected';
    return UserFacingFormatException(
      'Skin "$skinId" is already installed from $existing, so $rejected '
      'instead of replacing it. Two sources cannot provide the same skin id: '
      '$advice',
    );
  }

  Future<T> _awaitDistributionSource<T>(
    String key,
    Future<void>? previous,
    Completer<void> released,
    Future<T> Function() action,
  ) async {
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      released.complete();
      if (identical(_distributionSourceLocks[key], released.future)) {
        _distributionSourceLocks.remove(key);
      }
    }
  }

  Future<RemoteUpdateStatus> _installFromUrlAsRemoteBundled(
    String url, {
    bool markAsRemoteBundled = true,
    String? sourceIdentifier,
    String? expectedSkinId,
    bool manualInstall = false,
  }) => _serializeDistributionSource(
    _SkinDistributionSource.parse(sourceIdentifier ?? url),
    () => _downloadAndInstallFromUrlAsRemoteBundled(
      url,
      markAsRemoteBundled: markAsRemoteBundled,
      sourceIdentifier: sourceIdentifier,
      expectedSkinId: expectedSkinId,
      manualInstall: manualInstall,
    ),
  );

  Future<RemoteUpdateStatus> _downloadAndInstallFromUrlAsRemoteBundled(
    String url, {
    bool markAsRemoteBundled = true,
    String? sourceIdentifier,
    String? expectedSkinId,
    bool manualInstall = false,
  }) async {
    try {
      final trackedSource = sourceIdentifier ?? url;
      final distributionSource = _SkinDistributionSource.parse(trackedSource);
      final boundSkinId = distributionSource == null
          ? expectedSkinId
          : await _resolveDistributionSkinId(
              distributionSource,
              expectedSkinId: expectedSkinId,
            );

      final headResponse = await http.head(Uri.parse(url));
      final etag = headResponse.headers['etag'];
      final lastModified = headResponse.headers['last-modified'];

      final WebUIReaMetadata? existingMetadata;
      if (boundSkinId != null) {
        existingMetadata = _skinMetadata[boundSkinId];
      } else if (distributionSource != null) {
        existingMetadata = null;
      } else {
        existingMetadata = _skinMetadata.values
            .where((meta) => meta.sourceUrl == trackedSource)
            .firstOrNull;
      }
      final installSkinId = boundSkinId ?? existingMetadata?.skinId;

      bool needsUpdate = true;
      if (existingMetadata != null) {
        if (etag != null && etag == existingMetadata.etag) {
          needsUpdate = false;
          _log.info('Skin from $url is up to date (ETag match)');
        } else if (lastModified != null &&
            lastModified == existingMetadata.lastModified) {
          needsUpdate = false;
          _log.info('Skin from $url is up to date (Last-Modified match)');
        }
      }

      if (existingMetadata != null && !needsUpdate) {
        if (await _confirmSameSourceCacheHit(existingMetadata, trackedSource)) {
          return RemoteUpdateStatus.alreadyCurrent;
        }
        _log.info(
          'Installed package for "${existingMetadata.skinId}" is missing, '
          'incomplete or does not match $url; reinstalling',
        );
      }

      _log.info('Downloading WebUI from URL: $url');

      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) {
        throw remoteHttpError(response.statusCode);
      }

      final tempDir = await Directory(await AppDirectories.temp)
          .createTemp('webui_install');
      final tempFile = File('${tempDir.path}/skin.zip');
      await tempFile.writeAsBytes(response.bodyBytes);

      String? commitHash;

      if (url.contains('github.com')) {
        commitHash = _extractGitHubCommitHash(url);
      }

      String installedSkinId;
      try {
        installedSkinId = await _installFromZip(
          tempFile.path,
          expectedSkinId: installSkinId,
          trackedSource: trackedSource,
          manualInstall: manualInstall,
          publishMetadata: (skinId) async {
            if (markAsRemoteBundled) {
              _remoteBundledSkinIds.add(skinId);
              await _saveRemoteBundledSkinIds();
            }

            _skinMetadata[skinId] = WebUIReaMetadata(
              skinId: skinId,
              sourceUrl: trackedSource,
              etag: etag,
              lastModified: lastModified,
              commitHash: commitHash,
              installedVersion: await _installedPackageVersion(skinId),
              installedAt: DateTime.now(),
              lastChecked: DateTime.now(),
            );
            await _saveSkinMetadata();
          },
        );
      } finally {
        await tempDir.delete(recursive: true);
      }

      if (!markAsRemoteBundled) {
        await _reconcileRemoteBundledClassification(
          installedSkinId,
          trackedSource,
        );
      }

      _log.info('Installed/updated remote bundled skin: $installedSkinId');

      await _scanInstalledSkins();

      _log.info('Successfully installed remote bundled WebUI from URL: $url');
      return RemoteUpdateStatus.updated;
    } catch (e) {
      _log.severe('Failed to install WebUI from URL: $url', e);
      rethrow;
    }
  }

  String? _extractGitHubCommitHash(String url) {
    try {
      final match = RegExp(
        r'github\.com/([^/]+)/([^/]+)/archive/refs/heads/([^\.]+)\.zip',
      ).firstMatch(url);

      if (match != null) {
        final branch = match.group(3);
        return 'branch:$branch';
      }

      return null;
    } catch (e) {
      _log.warning('Failed to extract GitHub commit hash from URL: $url', e);
      return null;
    }
  }

  Future<void> removeSkin(String skinId) async {
    if (!_installedSkins.containsKey(skinId)) {
      throw Exception('Skin not found: $skinId');
    }
    if (_installedSkins[skinId]!.isBundled) {
      throw Exception('Cannot remove bundled skin: $skinId');
    }

    await _serializeSkinDestination(skinId, () async {
      final skin = _installedSkins[skinId];
      if (skin == null) throw Exception('Skin not found: $skinId');
      if (skin.isBundled) {
        throw Exception('Cannot remove bundled skin: $skinId');
      }
      _suspendedPublicationInstallations.add(skinId);
      _notifyPublicationInstallationsChanged();
      try {
        await _revokeInstallationIdentity(Directory(skin.path));

        final skinDir = Directory(skin.path);
        if (skinDir.existsSync()) {
          await skinDir.delete(recursive: true);
          _log.info('Removed skin: $skinId');
        }

        _installedSkins.remove(skinId);
        _assetBundledProbeMisses.remove(skinId);
        await _clearDetachedRecovery(skinId);

        if (_skinMetadata.containsKey(skinId)) {
          _skinMetadata.remove(skinId);
          await _saveSkinMetadata();
        }
      } finally {
        _suspendedPublicationInstallations.remove(skinId);
        _notifyPublicationInstallationsChanged();
      }
    });
  }

  bool isSkinInstalled(String skinId) {
    return _installedSkins.containsKey(skinId);
  }

  String getSkinPath(String skinId) {
    final skin = _installedSkins[skinId];
    if (skin == null) {
      throw Exception('Skin not found: $skinId');
    }
    return skin.path;
  }

  Future<void> _loadAssetSeededSkinIds() async {
    try {
      final registryFile = File(
        '${_webUIDir.path}/.bundled_asset_registry.json',
      );
      if (!registryFile.existsSync()) return;
      final contents = await registryFile.readAsString();
      final List<dynamic> skinIds = jsonDecode(contents);
      _assetSeededSkinIds.addAll(skinIds.cast<String>());
    } catch (e) {
      _log.warning('Failed to load bundled asset registry', e);
    }
  }

  Future<void> _recordAssetSeededSkin(String skinId) async {
    if (!isManagedSkinIdentifier(skinId)) return;
    if (!_assetSeededSkinIds.add(skinId)) return;
    try {
      final registryFile = File(
        '${_webUIDir.path}/.bundled_asset_registry.json',
      );
      await registryFile.writeAsString(
        jsonEncode(_assetSeededSkinIds.toList()),
      );
    } catch (e) {
      _log.warning('Failed to save bundled asset registry', e);
    }
  }

  Future<bool> _isBundledSkinWithAssetEvidence(String skinId) async {
    if (_isBundledSkin(skinId)) return true;
    if (!_skinDirectoryHasInstalledFiles(skinId)) return false;
    if (!_assetBundledProbeMisses.add(skinId)) return false;
    if (await _hasRecordedIndependentSource(skinId)) return false;
    if (!await _bundledAssetMatchesInstalledPackage(skinId)) return false;
    await _recordAssetSeededSkin(skinId);
    return true;
  }

  Future<bool> _hasRecordedIndependentSource(String skinId) async {
    final recorded = _SkinDistributionSource.identityOf(
      _skinMetadata[skinId]?.sourceUrl,
    );
    if (recorded == null) return false;
    return !await _isConfiguredPublisherOfBundledAsset(skinId, recorded);
  }

  Future<bool> _bundledAssetMatchesInstalledPackage(String skinId) async {
    final declarations = await _readBundledSkinDeclarations();
    final candidates = declarations?[skinId];
    if (candidates == null || candidates.length != 1) return false;
    final packagePath = '${_webUIDir.path}/$skinId';
    try {
      if (await FileSystemEntity.type(packagePath, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      final installed = await _readCleanSkinInstalledLayout(packagePath);
      final mismatch = await _compareCleanSkinPackageContent(
        packagePath,
        installed,
        candidates.single,
      );
      return mismatch == null;
    } on _CleanSkinRejected {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  Future<Map<String, List<_CleanSkinBundledSource>>?>
  _readBundledSkinDeclarations() async {
    final sourceIds = await _readBundledSkinSourceIds();
    if (sourceIds == null) return null;
    final declarations = <String, List<_CleanSkinBundledSource>>{};
    var inspectedBytes = 0;
    for (final sourceId in sourceIds) {
      final assetKey = '$_bundledSkinAssetPrefix$sourceId.zip';
      final bytes = await _loadBundledSkinAsset(assetKey);
      if (bytes == null) return null;
      inspectedBytes += bytes.length;
      if (inspectedBytes > _maxCleanSkinSourcesBytes) return null;
      if (bytes.length > _maxBundledSkinArchiveBytes) return null;
      final layout = _readCleanSkinArchiveLayout(bytes);
      if (layout == null) return null;
      final declaredSkinId = _declaredBundledSkinId(layout);
      if (declaredSkinId == null) return null;
      (declarations[declaredSkinId] ??= []).add(
        _CleanSkinBundledSource(
          assetKey: assetKey,
          headers: layout.headers,
          sizes: layout.sizes,
        ),
      );
    }
    return declarations;
  }

  String? _declaredBundledSkinId(_CleanSkinArchiveLayout layout) {
    final declaration = _readCleanSkinArchiveDeclaration(layout);
    if (declaration == null || !isManagedSkinIdentifier(declaration)) {
      return null;
    }
    return declaration;
  }

  Future<void> _refreshAssetBundledSkinIds() async {
    final declarations = await _readBundledSkinDeclarations();
    if (declarations == null) return;
    for (final entry in declarations.entries) {
      if (entry.value.length != 1) continue;
      await _isBundledSkinWithAssetEvidence(entry.key);
    }
  }

  Future<void> _loadDetachedRecoveryFingerprints() async {
    try {
      final recordFile = File('${_webUIDir.path}/$_detachedRecoveryFileName');
      if (!recordFile.existsSync()) return;
      final decoded = jsonDecode(await recordFile.readAsString());
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final skinId = entry.key;
        final fingerprint = entry.value;
        if (skinId is! String || fingerprint is! String) continue;
        if (!isManagedSkinIdentifier(skinId)) continue;
        _detachedRecoveryFingerprints[skinId] = fingerprint;
      }
    } catch (e) {
      _log.warning('Failed to load detached skin recovery records', e);
    }
  }

  Future<void> _saveDetachedRecoveryFingerprints() async {
    try {
      final recordFile = File('${_webUIDir.path}/$_detachedRecoveryFileName');
      if (_detachedRecoveryFingerprints.isEmpty) {
        if (recordFile.existsSync()) await recordFile.delete();
        return;
      }
      await recordFile.writeAsString(jsonEncode(_detachedRecoveryFingerprints));
    } catch (e) {
      _log.warning('Failed to save detached skin recovery records', e);
    }
  }

  Future<void> _pruneDetachedRecoveryFingerprints() async {
    final stale = <String>[];
    for (final entry in _detachedRecoveryFingerprints.entries) {
      if (_skinMetadata.containsKey(entry.key) ||
          await _installedPackageFingerprint(entry.key) != entry.value) {
        stale.add(entry.key);
      }
    }
    if (stale.isEmpty) return;
    for (final skinId in stale) {
      _detachedRecoveryFingerprints.remove(skinId);
    }
    await _saveDetachedRecoveryFingerprints();
  }

  Future<void> _recordDetachedRecovery(String skinId) async {
    final fingerprint = await _installedPackageFingerprint(skinId);
    if (fingerprint == null) return;
    _detachedRecoveryFingerprints[skinId] = fingerprint;
    await _saveDetachedRecoveryFingerprints();
  }

  Future<bool> _matchesDetachedRecovery(String skinId) async {
    final expected = _detachedRecoveryFingerprints[skinId];
    if (expected == null) return false;
    return await _installedPackageFingerprint(skinId) == expected;
  }

  Future<void> _rebindDetachedRecoveryAfterRestore(String skinId) async {
    if (!_detachedRecoveryFingerprints.containsKey(skinId)) return;
    final fingerprint = await _installedPackageFingerprint(skinId);
    if (fingerprint == null) {
      await _clearDetachedRecovery(skinId);
      return;
    }
    if (_detachedRecoveryFingerprints[skinId] == fingerprint) return;
    _detachedRecoveryFingerprints[skinId] = fingerprint;
    await _saveDetachedRecoveryFingerprints();
  }

  Future<void> _clearDetachedRecovery(String skinId) async {
    if (_detachedRecoveryFingerprints.remove(skinId) == null) return;
    await _saveDetachedRecoveryFingerprints();
  }

  Future<String?> _installedPackageFingerprint(String skinId) async {
    if (!isManagedSkinIdentifier(skinId)) return null;
    final directory = Directory('${_webUIDir.path}/$skinId');
    try {
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return null;
      }
      final stat = await directory.stat();
      final entries = <String>[
        '${p.normalize(directory.path)}|'
            '${stat.changed.microsecondsSinceEpoch}|'
            '${stat.modified.microsecondsSinceEpoch}',
      ];
      var totalBytes = 0;
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final length = await entity.length();
        totalBytes += length;
        if (totalBytes > _maxDetachedRecoveryFingerprintBytes) return null;
        final bytes = await entity.readAsBytes();
        entries.add(
          '${p.relative(entity.path, from: directory.path)}|'
          '$length|${sha256.convert(bytes)}',
        );
      }
      if (entries.length == 1) return null;
      entries.sort();
      return sha256.convert(utf8.encode(entries.join('\n'))).toString();
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _loadRemoteBundledSkinIds() async {
    try {
      final registryFile = File(
        '${_webUIDir.path}/.remote_bundled_registry.json',
      );
      if (registryFile.existsSync()) {
        final contents = await registryFile.readAsString();
        final List<dynamic> skinIds = jsonDecode(contents);
        _remoteBundledSkinIds.addAll(skinIds.cast<String>());
        _log.fine(
          'Loaded ${_remoteBundledSkinIds.length} remote bundled skin IDs',
        );
      }
    } catch (e) {
      _log.warning('Failed to load remote bundled skin IDs registry', e);
    }
  }

  Future<void> _saveRemoteBundledSkinIds() async {
    try {
      final registryFile = File(
        '${_webUIDir.path}/.remote_bundled_registry.json',
      );
      await registryFile.writeAsString(
        jsonEncode(_remoteBundledSkinIds.toList()),
      );
      _log.fine(
        'Saved ${_remoteBundledSkinIds.length} remote bundled skin IDs',
      );
    } catch (e) {
      _log.warning('Failed to save remote bundled skin IDs registry', e);
    }
  }

  Future<void> _loadSkinMetadata() async {
    try {
      final metadataFile = File('${_webUIDir.path}/.rea_metadata.json');
      if (metadataFile.existsSync()) {
        final contents = await metadataFile.readAsString();
        final Map<String, dynamic> json = jsonDecode(contents);

        for (final entry in json.entries) {
          _skinMetadata[entry.key] = WebUIReaMetadata.fromStorageJson(
            entry.value as Map<String, dynamic>,
          );
        }

        _log.fine('Loaded metadata for ${_skinMetadata.length} skins');
      }
    } catch (e) {
      _log.warning('Failed to load skin metadata', e);
    }
  }

  Future<void> _saveSkinMetadata() async {
    try {
      final metadataFile = File('${_webUIDir.path}/.rea_metadata.json');
      final json = <String, dynamic>{};

      for (final entry in _skinMetadata.entries) {
        json[entry.key] = entry.value.toStorageJson();
      }

      await metadataFile.writeAsString(
        JsonEncoder.withIndent('  ').convert(json),
      );
      _log.fine('Saved metadata for ${_skinMetadata.length} skins');
    } catch (e) {
      _log.warning('Failed to save skin metadata', e);
    }
  }

  Future<void> _copyBundledSkins() async {
    for (final assetPath in _bundledAssetPaths) {
      try {
        final skinId = assetPath.split('/').where((s) => s.isNotEmpty).last;
        final destDir = Directory('${_webUIDir.path}/$skinId');

        if (destDir.existsSync() && destDir.listSync().isNotEmpty) {
          _log.fine('Bundled skin already exists: $skinId');
          continue;
        }

        if (await _hasRecordedIndependentSource(skinId)) {
          _log.warning(
            'Skipping bundled asset seeding for "$skinId": the skin id is '
            'reserved by another source',
          );
          continue;
        }

        if (_skinIdOccupiedOutsideCanonicalDirectory(skinId)) {
          _log.warning(
            'Skipping bundled asset seeding for "$skinId": the skin id is '
            'provided by another local directory',
          );
          continue;
        }

        destDir.createSync(recursive: true);

        await _copyAssetFolder(assetPath, destDir.path);

        _log.info('Copied bundled skin: $skinId');
      } catch (e) {
        _log.warning('Failed to copy bundled skin from $assetPath', e);
      }
    }

    final declarations = await _readBundledSkinDeclarations();
    if (declarations == null) {
      _log.warning('Failed to load bundled skins manifest');
      return;
    }
    final seeds = <String, String>{
      for (final entry in declarations.entries)
        if (entry.value.length == 1) entry.key: entry.value.single.assetKey,
    };

    await installBundledSkinList(seeds.keys.toList(), (skinId) async {
      final destDir = Directory('${_webUIDir.path}/$skinId');
      if (destDir.existsSync() && destDir.listSync().isNotEmpty) {
        _log.fine('Bundled skin already exists: $skinId');
        return;
      }

      if (_skinIdOccupiedOutsideCanonicalDirectory(skinId)) {
        _log.warning(
          'Skipping bundled asset seeding for "$skinId": the skin id is '
          'provided by another local directory',
        );
        return;
      }

      final assetKey = seeds[skinId]!;
      final sourceId = _cleanSkinSourceIdFromAssetKey(assetKey)!;
      final zipData = await rootBundle.load(assetKey);
      final tempFile = File('${_webUIDir.path}/$sourceId.zip');
      await tempFile.writeAsBytes(
        zipData.buffer.asUint8List(
          zipData.offsetInBytes,
          zipData.lengthInBytes,
        ),
      );

      try {
        await _installFromZip(
          tempFile.path,
          overwriteIfExists: false,
          seedBundledAsset: true,
          publishMetadata: _recordAssetSeededSkin,
        );
        _log.info('Installed bundled skin from asset: $skinId');
      } finally {
        if (tempFile.existsSync()) await tempFile.delete();
      }
    }, log: _log);
  }

  Future<void> _copyAssetFolder(String assetPath, String destPath) async {
    try {
      final commonFiles = [
        'index.html',
        'style.css',
        'script.js',
        'app.js',
        'main.js',
        'favicon.ico',
        'manifest.json',
        'README.md',
      ];

      for (final fileName in commonFiles) {
        try {
          final assetFile = '$assetPath$fileName';
          final content = await rootBundle.loadString(assetFile);
          final destFile = File('$destPath/$fileName');
          await destFile.writeAsString(content);
          _log.fine('Copied asset file: $fileName');
        } catch (e) {
          continue;
        }
      }
    } catch (e) {
      _log.warning('Error copying asset folder $assetPath', e);
      rethrow;
    }
  }

  Future<void> _scanInstalledSkins() async {
    final installedSkins = <String, WebUISkin>{};
    final skinPaths = <String, List<String>>{};

    if (!_webUIDir.existsSync()) {
      _installedSkins.clear();
      _skinPaths.clear();
      _notifyPublicationInstallationsChanged();
      return;
    }

    final directories = _webUIDir.listSync().whereType<Directory>().where(
      (dir) => p.basename(dir.path) != _stagingDirName,
    );

    for (final dir in directories) {
      try {
        final skinId = p.basename(dir.path);

        final reaMetadata = _skinMetadata[skinId];

        final skinManifestFile = File('${dir.path}/skin-manifest.json');
        final manifestFile = File('${dir.path}/manifest.json');
        WebUISkin skin;

        Map<String, dynamic>? skinMeta;
        if (skinManifestFile.existsSync()) {
          skinMeta = jsonDecode(
            await skinManifestFile.readAsString(),
          ) as Map<String, dynamic>;
        } else if (manifestFile.existsSync()) {
          skinMeta = jsonDecode(
            await manifestFile.readAsString(),
          ) as Map<String, dynamic>;
        }

        if (skinMeta != null) {
          skin = WebUISkin(
            id: skinMeta['id'] as String? ?? skinId,
            name: skinMeta['name'] as String? ?? skinId,
            path: dir.path,
            description: skinMeta['description'] as String?,
            version: skinMeta['version'] as String?,
            isBundled: _isBundledSkin(skinId),
            reaMetadata: reaMetadata,
          );
        } else {
          skin = WebUISkin(
            id: skinId,
            name: skinId,
            path: dir.path,
            isBundled: _isBundledSkin(skinId),
            reaMetadata: reaMetadata,
          );
        }

        if (!isSafePathComponent(skin.id)) {
          _log.warning(
            'Skipping skin with unsafe id "${skin.id}" at ${dir.path}',
          );
          continue;
        }

        (skinPaths[skin.id] ??= []).add(skin.path);
        final existing = installedSkins[skin.id];
        if (existing != null && p.basename(existing.path) == skin.id) {
          continue;
        }
        installedSkins[skin.id] = skin;
        _log.fine('Found skin: ${skin.id} at ${skin.path}');
      } catch (e) {
        _log.warning('Failed to load skin from ${dir.path}', e);
      }
    }
    _installedSkins
      ..clear()
      ..addAll(installedSkins);
    _skinPaths
      ..clear()
      ..addAll(skinPaths);
    _notifyPublicationInstallationsChanged();
  }

  bool _isBundledSkin(String skinId) {
    final isAssetBundled = _bundledAssetPaths.any((path) {
      final bundledId = path.split('/').where((s) => s.isNotEmpty).last;
      return bundledId == skinId;
    });

    if (isAssetBundled) return true;

    if (_assetSeededSkinIds.contains(skinId)) return true;

    return _remoteBundledSkinIds.contains(skinId);
  }

  Future<String> _installFromZip(
    String zipPath, {
    bool overwriteIfExists = true,
    String? expectedSkinId,
    String? trackedSource,
    bool manualInstall = false,
    bool seedBundledAsset = false,
    Future<void> Function(String skinId)? publishMetadata,
  }) async {
    _log.info('Installing WebUI from zip: $zipPath');

    final tempDir = await Directory(await AppDirectories.temp)
        .createTemp('webui_extract');

    try {
      final bytes = await File(zipPath).readAsBytes();
      final Archive archive;
      try {
        archive = ZipDecoder().decodeBytes(bytes);
      } catch (e, st) {
        _log.warning('Failed to decode skin archive: $zipPath', e, st);
        throw const UserFacingFormatException(
          'The file is not a valid skin archive.',
        );
      }
      if (archive.files.isEmpty) {
        _log.warning('Skin archive has no entries: $zipPath');
        throw const UserFacingFormatException(
          'The file is not a valid skin archive.',
        );
      }

      final ExtractionResult extraction;
      try {
        extraction = extractArchiveToDirectory(
          archive,
          tempDir,
          sanitize: Platform.isWindows,
          strict: true,
          log: _log,
        );
      } catch (e, st) {
        _log.warning('Failed to extract skin archive: $zipPath', e, st);
        throw const UserFacingFormatException(
          'The skin archive is damaged and could not be extracted.',
        );
      }
      if (extraction.extracted == 0) {
        _log.warning('Skin archive contains no files: $zipPath');
        throw const UserFacingFormatException(
          'The skin archive does not contain any files.',
        );
      }

      return await _installFromDirectory(
        _selectCandidateRoot(tempDir),
        overwriteIfExists: overwriteIfExists,
        expectedSkinId: expectedSkinId,
        trackedSource: trackedSource,
        manualInstall: manualInstall,
        seedBundledAsset: seedBundledAsset,
        publishMetadata: publishMetadata,
      );
    } finally {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    }
  }

  Directory _selectCandidateRoot(Directory extractDir) {
    final extractedContents = extractDir.listSync();
    if (extractedContents.length == 1 && extractedContents.first is Directory) {
      return extractedContents.first as Directory;
    }
    return extractDir;
  }

  Future<String> _installFromDirectory(
    Directory sourceDir, {
    bool overwriteIfExists = true,
    String? expectedSkinId,
    String? trackedSource,
    bool manualInstall = false,
    bool seedBundledAsset = false,
    Future<void> Function(String skinId)? publishMetadata,
  }) async {
    final declaredSkinId = await _readCandidateSkinId(sourceDir);
    final skinId =
        expectedSkinId ?? declaredSkinId ?? p.basename(sourceDir.path);
    final source = _SkinDistributionSource.identityOf(trackedSource);

    if (!isSafePathComponent(skinId)) {
      throw const UserFacingFormatException(
        'Unsafe skin id: must be a single safe path component',
      );
    }

    if (skinId == _stagingDirName || declaredSkinId == _stagingDirName) {
      throw const UserFacingFormatException(
        'The skin package declares a reserved skin id.',
      );
    }

    if (expectedSkinId != null &&
        declaredSkinId != null &&
        declaredSkinId != expectedSkinId) {
      if (source != null) {
        throw _skinDistributionSkinIdMismatch(
          source,
          expectedSkinId,
          declaredSkinId,
        );
      }
      throw const UserFacingFormatException(
        'The skin package declares a different skin id than the installed '
        'skin.',
      );
    }

    if (!File('${sourceDir.path}/index.html').existsSync()) {
      throw const UserFacingFormatException(
        'The skin package does not contain an index.html file.',
      );
    }

    final destDir = Directory('${_webUIDir.path}/$skinId');
    final assignPublicationIdentity =
        publishMetadata != null && !seedBundledAsset;

    return _serializeSkinDestination(skinId, () async {
      final destExists = destDir.existsSync();
      final destHasFiles = destExists && destDir.listSync().isNotEmpty;
      if (!seedBundledAsset || overwriteIfExists) {
        await _assertNoCrossSourceReplacement(
          skinId,
          trackedSource: trackedSource,
          manualInstall: manualInstall,
        );
      }
      if (!overwriteIfExists && !destHasFiles) {
        if (await _hasRecordedIndependentSource(skinId) ||
            (seedBundledAsset &&
                _skinIdOccupiedOutsideCanonicalDirectory(skinId))) {
          _log.warning(
            'Skipping bundled asset seeding for "$skinId": the skin id is '
            'reserved by another source',
          );
          return skinId;
        }
      }
      if (destHasFiles && !overwriteIfExists) {
        _log.info(
          'Skin "$skinId" already installed; skipping to avoid clobbering existing copy',
        );
        return skinId;
      }

      _assetBundledProbeMisses.remove(skinId);

      final restoresDetachedRecovery = await _matchesDetachedRecovery(skinId);
      _suspendedPublicationInstallations.add(skinId);
      try {
        await _replaceInstalledSkin(
          sourceDir,
          destDir,
          skinId: skinId,
          replaceExisting: destExists,
          restoreDetachedRecovery: restoresDetachedRecovery,
          assignPublicationIdentity: assignPublicationIdentity,
        );

        _log.info('Installed WebUI skin: $skinId at ${destDir.path}');

        await publishMetadata?.call(skinId);

        await _clearDetachedRecovery(skinId);
      } finally {
        _suspendedPublicationInstallations.remove(skinId);
        _notifyPublicationInstallationsChanged();
      }

      return skinId;
    });
  }

  Future<String?> _readCandidateSkinId(Directory sourceDir) async {
    for (final manifestName in const ['skin-manifest.json', 'manifest.json']) {
      final manifestFile = File('${sourceDir.path}/$manifestName');
      if (!manifestFile.existsSync()) continue;

      final Map<String, dynamic> manifest;
      try {
        manifest = jsonDecode(
          await manifestFile.readAsString(),
        ) as Map<String, dynamic>;
      } catch (e, st) {
        _log.warning(
          'Failed to read $manifestName in ${sourceDir.path}',
          e,
          st,
        );
        throw const UserFacingFormatException(
          'The skin manifest is not valid JSON.',
        );
      }

      final invalidField = invalidSkinManifestField(manifest);
      if (invalidField != null) {
        _log.warning(
          'Skin manifest $manifestName in ${sourceDir.path} has a non-string '
          '"$invalidField": ${manifest[invalidField]}',
        );
        throw UserFacingFormatException(
          'The skin manifest has an invalid "$invalidField" value.',
        );
      }

      return manifest['id'] as String?;
    }

    return null;
  }

  Future<void> _replaceInstalledSkin(
    Directory sourceDir,
    Directory destDir, {
    required String skinId,
    required bool replaceExisting,
    required bool restoreDetachedRecovery,
    required bool assignPublicationIdentity,
  }) async {
    final stagingRoot = Directory('${_webUIDir.path}/$_stagingDirName')
      ..createSync(recursive: true);
    Directory? candidate;
    Directory? previous;
    var keepPrevious = false;

    try {
      candidate = stagingRoot.createTempSync('candidate_');
      await copySkinFiles(sourceDir, candidate);
      if (assignPublicationIdentity) {
        await _writeInstallationId(candidate, _newInstallationId());
      }

      if (replaceExisting) {
        previous = _reserveDirectoryPath(stagingRoot, 'previous_');
        try {
          await moveSkinDirectory(destDir, previous);
        } catch (e, st) {
          _log.severe('Failed to move aside ${destDir.path}', e, st);
          rethrow;
        }
      }

      try {
        await moveSkinDirectory(candidate, destDir);
        candidate = null;
      } catch (e, st) {
        _log.severe(
          'Failed to move the staged skin into ${destDir.path}',
          e,
          st,
        );
        final movedAside = previous;
        if (movedAside != null) {
          try {
            await moveSkinDirectory(movedAside, destDir);
            previous = null;
            if (restoreDetachedRecovery) {
              await _rebindDetachedRecoveryAfterRestore(skinId);
            }
          } catch (restoreError, restoreStack) {
            keepPrevious = true;
            _log.severe(
              'Failed to restore the previous skin at ${destDir.path}; '
              'it is preserved at ${movedAside.path}',
              restoreError,
              restoreStack,
            );
          }
        }
        rethrow;
      }
    } finally {
      if (candidate != null) _deleteDirectoryQuietly(candidate);
      if (!keepPrevious && previous != null) {
        _deleteDirectoryQuietly(previous);
      }
      if (stagingRoot.existsSync() && stagingRoot.listSync().isEmpty) {
        _deleteDirectoryQuietly(stagingRoot);
      }
    }
  }

  Directory _reserveDirectoryPath(Directory parent, String prefix) {
    final reserved = parent.createTempSync(prefix);
    reserved.deleteSync();
    return reserved;
  }

  void _deleteDirectoryQuietly(Directory directory) {
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } catch (e, st) {
      _log.warning('Failed to clean up ${directory.path}', e, st);
    }
  }

  @visibleForTesting
  Future<void> copySkinFiles(Directory source, Directory destination) =>
      _copyDirectory(source, destination);

  @visibleForTesting
  Future<void> moveSkinDirectory(
    Directory source,
    Directory destination,
  ) async {
    await source.rename(destination.path);
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    await for (final entity in source.list(recursive: false)) {
      final fileName = p.basename(entity.path);
      if (fileName == _installationIdFileName) continue;

      if (entity is File) {
        final newFile = File(p.join(destination.path, fileName));
        await entity.copy(newFile.path);
      } else if (entity is Directory) {
        final newDir = Directory(p.join(destination.path, fileName));
        newDir.createSync(recursive: true);
        await _copyDirectory(entity, newDir);
      }
    }
  }

  Future<void> reset() async {
    for (final skin in _installedSkins.values.toList()) {
      if (!skin.isBundled) {
        try {
          await removeSkin(skin.id);
        } catch (e) {
          _log.warning('Failed to remove skin during reset: ${skin.id}', e);
        }
      }
    }

    await _scanInstalledSkins();
  }
}
