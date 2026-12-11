import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// Schema version of the durable evidence snapshot this build writes.
const int firmwareReleaseEvidenceSchemaVersion = 1;

/// Fixed snapshot file name inside whichever directory the composition root
/// injects; nothing here derives a path from a request.
const String firmwareReleaseEvidenceFileName = 'firmware-release-evidence.json';

/// Byte bound of the whole snapshot, applied to reads and to writes.
const int firmwareReleaseEvidenceMaxFileBytes = 16 * 1024;

/// Distance from the reading clock within which an entry is still offered.
const Duration firmwareReleaseEvidenceMaxAge = Duration(days: 90);

const int _maxReleaseId = 1000000000000000;
const int _maxAssetId = 1000000000000000;
const int _maxDescriptorBytes = 1024 * 1024;
const int _maxArchiveBytes = 512 * 1024 * 1024;
const int _maxTimestampLength = 32;

const Set<String> _envelopeKeys = {'schemaVersion', 'streams'};
const Set<String> _entryKeys = {'status', 'checkedAt', 'release'};
const Set<String> _releaseKeys = {
  'repository',
  'releaseId',
  'releaseTag',
  'releaseVersion',
  'isPrerelease',
  'descriptorAssetId',
  'descriptorByteLength',
  'descriptorSha256',
  'archiveAssetId',
  'archiveByteLength',
  'archiveSha256',
};

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

/// Durable, bounded last known discovery evidence in one JSON file.
///
/// The snapshot holds at most the four streams, each with its completed status,
/// its original observation time and, for an available answer, the safe
/// [FirmwareReleaseEvidenceIdentity]. URLs, headers, credentials, descriptor
/// bodies, archive bytes and selection targets have no representation here, so
/// a restored entry can only ever be displayed.
///
/// Semantics:
/// - A missing, unreadable, oversized, malformed or mismatched snapshot is
///   absent evidence, never a completed empty stream.
/// - A snapshot whose top-level schema parses and is newer than
///   [firmwareReleaseEvidenceSchemaVersion] is left untouched and is not
///   reported as evidence, whatever else its envelope contains.
/// - An entry is offered only while its original observation is no more than
///   [maxAge] before the reading clock. An observation later than that clock is
///   not offered, so an entry is never reported with a negative age or as
///   freshly observed.
/// - Otherwise a corrupt snapshot is replaced by the next completed answer, so
///   damaged display metadata never blocks new discovery.
/// - Each [record] merges one stream and rewrites the file once through a
///   uniquely named staging directory under the same parent and a rename.
///   Writes are serialised within this instance; there is no cross-process
///   lock.
final class FirmwareReleaseEvidenceFileStore
    implements FirmwareReleaseEvidenceStore {
  FirmwareReleaseEvidenceFileStore({
    required this.file,
    required this.repository,
    this.maxAge = firmwareReleaseEvidenceMaxAge,
  }) : assert(maxAge > Duration.zero);

  final File file;

  final String repository;

  final Duration maxAge;

  Future<void> _tail = Future<void>.value();

  @override
  Future<FirmwareReleaseEvidence?> restore({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) => _serialised(() async {
    final snapshot = await _read();
    return snapshot.entries[_streamKey(family, channel)];
  });

  @override
  Future<bool> record(FirmwareReleaseEvidence evidence) =>
      _serialised(() async {
        if (!_isRecordable(evidence)) return false;
        final snapshot = await _read();
        if (!snapshot.writable) return false;
        return _write({
          ...snapshot.entries,
          _streamKey(evidence.family, evidence.channel): evidence,
        });
      });

  Future<T> _serialised<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  bool _isRecordable(FirmwareReleaseEvidence evidence) {
    final identity = evidence.identity;
    if (!evidence.isConsistent) return false;
    if (identity == null) return true;
    if (identity.repository != repository) return false;
    if (identity.isPrerelease != evidence.channel.isPrerelease) return false;
    if (!_isPositiveAtMost(identity.releaseId, _maxReleaseId)) return false;
    if (!_isPositiveAtMost(identity.descriptorAssetId, _maxAssetId)) {
      return false;
    }
    if (!_isPositiveAtMost(identity.archiveAssetId, _maxAssetId)) return false;
    if (!_isPositiveAtMost(
      identity.descriptorByteLength,
      _maxDescriptorBytes,
    )) {
      return false;
    }
    if (!_isPositiveAtMost(identity.archiveByteLength, _maxArchiveBytes)) {
      return false;
    }
    if (!_sha256Pattern.hasMatch(identity.descriptorSha256)) return false;
    if (!_sha256Pattern.hasMatch(identity.archiveSha256)) return false;
    final FirmwareReleaseTag tag;
    try {
      tag = FirmwareReleaseTag.parse(identity.releaseTag);
    } on FormatException {
      return false;
    }
    return tag.family == evidence.family &&
        tag.channel == evidence.channel &&
        tag.releaseVersion == identity.releaseVersion;
  }

  Future<_Snapshot> _read() async {
    final FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(file.path, followLinks: false);
    } on FileSystemException {
      return _Snapshot.emptyUnwritable;
    }
    if (type == FileSystemEntityType.notFound) return _Snapshot.empty;
    if (type != FileSystemEntityType.file) return _Snapshot.emptyUnwritable;

    final bytes = await _readBounded();
    if (bytes == null) return _Snapshot.emptyUnwritable;
    return _decode(bytes);
  }

  /// Reads at most the byte bound plus one byte through one opened handle, so a
  /// snapshot that grew since it was reached is refused instead of allocated.
  Future<List<int>?> _readBounded() async {
    const limit = firmwareReleaseEvidenceMaxFileBytes + 1;
    final RandomAccessFile handle;
    try {
      handle = await file.open(mode: FileMode.read);
    } on FileSystemException {
      return null;
    }
    try {
      final bytes = <int>[];
      while (bytes.length < limit) {
        final chunk = await handle.read(limit - bytes.length);
        if (chunk.isEmpty) break;
        bytes.addAll(chunk);
      }
      return bytes.length > firmwareReleaseEvidenceMaxFileBytes ? null : bytes;
    } on FileSystemException {
      return null;
    } finally {
      await _closeQuietly(handle);
    }
  }

  _Snapshot _decode(List<int> bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return _Snapshot.empty;
    }
    if (decoded is! Map<String, dynamic>) return _Snapshot.empty;

    final version = decoded['schemaVersion'];
    if (version is int && version > firmwareReleaseEvidenceSchemaVersion) {
      return _Snapshot.emptyUnwritable;
    }
    if (!_hasExactKeys(decoded, _envelopeKeys)) return _Snapshot.empty;
    if (version is! int || version != firmwareReleaseEvidenceSchemaVersion) {
      return _Snapshot.empty;
    }

    final streams = decoded['streams'];
    if (streams is! Map<String, dynamic>) return _Snapshot.empty;

    final entries = <String, FirmwareReleaseEvidence>{};
    for (final stream in streams.entries) {
      final key = _parseStreamKey(stream.key);
      if (key == null) return _Snapshot.empty;
      final evidence = _decodeEntry(key.$1, key.$2, stream.value);
      if (evidence == null) return _Snapshot.empty;
      entries[stream.key] = evidence;
    }

    final now = clock.now();
    entries.removeWhere(
      (_, evidence) =>
          evidence.checkedAt.isAfter(now) ||
          now.difference(evidence.checkedAt) > maxAge,
    );
    return _Snapshot(entries, writable: true);
  }

  FirmwareReleaseEvidence? _decodeEntry(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
    Object? json,
  ) {
    if (json is! Map<String, dynamic>) return null;
    if (!_hasExactKeys(json, _entryKeys)) return null;

    final status = switch (json['status']) {
      'available' => FirmwareReleaseCheckStatus.available,
      'none_published' => FirmwareReleaseCheckStatus.nonePublished,
      _ => null,
    };
    if (status == null) return null;

    final checkedAt = _parseTimestamp(json['checkedAt']);
    if (checkedAt == null) return null;

    final release = json['release'];
    final identity = release == null
        ? null
        : _decodeIdentity(family, channel, release);
    if (release != null && identity == null) return null;

    final evidence = FirmwareReleaseEvidence(
      family: family,
      channel: channel,
      status: status,
      checkedAt: checkedAt,
      identity: identity,
    );
    return evidence.isConsistent ? evidence : null;
  }

  FirmwareReleaseEvidenceIdentity? _decodeIdentity(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
    Object? json,
  ) {
    if (json is! Map<String, dynamic>) return null;
    if (!_hasExactKeys(json, _releaseKeys)) return null;

    final repositoryValue = json['repository'];
    if (repositoryValue is! String || repositoryValue != repository) {
      return null;
    }

    final releaseId = _positiveAtMost(json['releaseId'], _maxReleaseId);
    final descriptorAssetId = _positiveAtMost(
      json['descriptorAssetId'],
      _maxAssetId,
    );
    final descriptorByteLength = _positiveAtMost(
      json['descriptorByteLength'],
      _maxDescriptorBytes,
    );
    final archiveAssetId = _positiveAtMost(json['archiveAssetId'], _maxAssetId);
    final archiveByteLength = _positiveAtMost(
      json['archiveByteLength'],
      _maxArchiveBytes,
    );
    if (releaseId == null ||
        descriptorAssetId == null ||
        descriptorByteLength == null ||
        archiveAssetId == null ||
        archiveByteLength == null) {
      return null;
    }

    final descriptorSha256 = json['descriptorSha256'];
    final archiveSha256 = json['archiveSha256'];
    if (descriptorSha256 is! String ||
        !_sha256Pattern.hasMatch(descriptorSha256) ||
        archiveSha256 is! String ||
        !_sha256Pattern.hasMatch(archiveSha256)) {
      return null;
    }

    final releaseTag = json['releaseTag'];
    final releaseVersionText = json['releaseVersion'];
    if (releaseTag is! String || releaseVersionText is! String) return null;
    final FirmwareReleaseTag tag;
    final FirmwareReleaseVersion version;
    try {
      tag = FirmwareReleaseTag.parse(releaseTag);
      version = FirmwareReleaseVersion.parse(releaseVersionText);
    } on FormatException {
      return null;
    }
    if (tag.family != family || tag.channel != channel) return null;
    if (tag.releaseVersion != version) return null;

    final isPrerelease = json['isPrerelease'];
    if (isPrerelease is! bool || isPrerelease != channel.isPrerelease) {
      return null;
    }

    return FirmwareReleaseEvidenceIdentity(
      repository: repositoryValue,
      releaseId: releaseId,
      releaseTag: releaseTag,
      releaseVersion: version,
      isPrerelease: isPrerelease,
      descriptorAssetId: descriptorAssetId,
      descriptorByteLength: descriptorByteLength,
      descriptorSha256: descriptorSha256,
      archiveAssetId: archiveAssetId,
      archiveByteLength: archiveByteLength,
      archiveSha256: archiveSha256,
    );
  }

  Future<bool> _write(Map<String, FirmwareReleaseEvidence> entries) async {
    final bytes = utf8.encode(
      jsonEncode({
        'schemaVersion': firmwareReleaseEvidenceSchemaVersion,
        'streams': {
          for (final entry in entries.entries)
            entry.key: _encodeEntry(entry.value),
        },
      }),
    );
    if (bytes.length > firmwareReleaseEvidenceMaxFileBytes) return false;

    final parent = file.parent;
    Directory? staging;
    try {
      if (!await parent.exists()) await parent.create(recursive: true);
      staging = await parent.createTemp(_stagingDirectoryPrefix);
      final staged = File('${staging.path}/$firmwareReleaseEvidenceFileName');
      final handle = await staged.open(mode: FileMode.writeOnly);
      try {
        await handle.writeFrom(bytes);
        await handle.flush();
      } finally {
        await handle.close();
      }
      await staged.rename(file.path);
      return true;
    } on FileSystemException {
      return false;
    } finally {
      if (staging != null) await _deleteQuietly(staging);
    }
  }

  Map<String, Object?> _encodeEntry(FirmwareReleaseEvidence evidence) {
    final identity = evidence.identity;
    return {
      'status': switch (evidence.status) {
        FirmwareReleaseCheckStatus.available => 'available',
        FirmwareReleaseCheckStatus.nonePublished => 'none_published',
        _ => throw ArgumentError.value(
          evidence.status,
          'evidence.status',
          'only a completed stream is stored',
        ),
      },
      'checkedAt': evidence.checkedAt.toUtc().toIso8601String(),
      'release': identity == null
          ? null
          : {
              'repository': identity.repository,
              'releaseId': identity.releaseId,
              'releaseTag': identity.releaseTag,
              'releaseVersion': identity.releaseVersion.toString(),
              'isPrerelease': identity.isPrerelease,
              'descriptorAssetId': identity.descriptorAssetId,
              'descriptorByteLength': identity.descriptorByteLength,
              'descriptorSha256': identity.descriptorSha256,
              'archiveAssetId': identity.archiveAssetId,
              'archiveByteLength': identity.archiveByteLength,
              'archiveSha256': identity.archiveSha256,
            },
    };
  }
}

final class _Snapshot {
  const _Snapshot(this.entries, {required this.writable});

  static const _Snapshot empty = _Snapshot(
    <String, FirmwareReleaseEvidence>{},
    writable: true,
  );

  static const _Snapshot emptyUnwritable = _Snapshot(
    <String, FirmwareReleaseEvidence>{},
    writable: false,
  );

  final Map<String, FirmwareReleaseEvidence> entries;

  /// Whether the next completed answer may replace what is on disk.
  final bool writable;
}

const String _stagingDirectoryPrefix = '.$firmwareReleaseEvidenceFileName.';

String _streamKey(
  FirmwareReleaseFamily family,
  FirmwareReleaseChannel channel,
) => '${family.wireName}/${channel.wireName}';

(FirmwareReleaseFamily, FirmwareReleaseChannel)? _parseStreamKey(String key) {
  final parts = key.split('/');
  if (parts.length != 2) return null;
  final family = FirmwareReleaseFamily.tryParse(parts[0]);
  final channel = FirmwareReleaseChannel.tryParse(parts[1]);
  if (family == null || channel == null) return null;
  return (family, channel);
}

bool _hasExactKeys(Map<String, dynamic> json, Set<String> keys) =>
    json.length == keys.length && json.keys.every(keys.contains);

int? _positiveAtMost(Object? value, int max) =>
    value is int && value > 0 && value <= max ? value : null;

bool _isPositiveAtMost(int value, int max) => value > 0 && value <= max;

DateTime? _parseTimestamp(Object? value) {
  if (value is! String || value.length > _maxTimestampLength) return null;
  final parsed = DateTime.tryParse(value);
  if (parsed == null || !parsed.isUtc) return null;
  return parsed.toUtc().toIso8601String() == value ? parsed : null;
}

Future<void> _closeQuietly(RandomAccessFile handle) async {
  try {
    await handle.close();
  } on FileSystemException {
    // A read handle that fails to close cannot change the bytes already read.
  }
}

Future<void> _deleteQuietly(Directory directory) async {
  try {
    await directory.delete(recursive: true);
  } on FileSystemException {
    // Only the staging directory this write created is ever passed here.
  }
}
