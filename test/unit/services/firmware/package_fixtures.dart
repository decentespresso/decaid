import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'release_fixtures.dart';

const String syntheticManifestEntryName = 'manifest.json';
const String syntheticImagePath = 'images/provisional-image.bin';
const String syntheticFirmwareRepository = 'decentespresso/decent-firmware';

/// Public-header markers the synthetic image profiles accept. They are not a
/// machine format: they only prove the injected seam is consulted on bytes.
const List<int> syntheticDe1ImageMarker = [0x53, 0x59, 0x4e, 0x44, 0x45, 0x31];
const List<int> syntheticBengleImageMarker = [0x53, 0x59, 0x4e, 0x42, 0x47];

Uint8List syntheticImage(String family, {int byteLength = 512}) {
  final marker = family == 'bengle'
      ? syntheticBengleImageMarker
      : syntheticDe1ImageMarker;
  final bytes = Uint8List(byteLength);
  for (var index = 0; index < byteLength; index++) {
    bytes[index] = index < marker.length
        ? marker[index]
        : (index * 7 + 11) & 0xff;
  }
  return bytes;
}

String syntheticSha256(List<int> bytes) => sha256.convert(bytes).toString();

final class SyntheticDe1ImageHeaderProfile
    implements FirmwareImageHeaderProfile {
  const SyntheticDe1ImageHeaderProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.de1;

  @override
  String get imageFormat => syntheticDe1ImageFormat;

  @override
  void validateImageHeader(Uint8List image) =>
      _requireMarker(image, syntheticDe1ImageMarker, 'de1');
}

final class SyntheticBengleImageHeaderProfile
    implements FirmwareImageHeaderProfile {
  const SyntheticBengleImageHeaderProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.bengle;

  @override
  String get imageFormat => syntheticBengleImageFormat;

  @override
  void validateImageHeader(Uint8List image) =>
      _requireMarker(image, syntheticBengleImageMarker, 'bengle');
}

const List<FirmwareImageHeaderProfile> syntheticImageHeaderProfiles = [
  SyntheticDe1ImageHeaderProfile(),
  SyntheticBengleImageHeaderProfile(),
];

/// A DE1 profile that accepts the image and then writes over the bytes it was
/// handed, so a package acquirer that hands out the same buffer it validated is
/// observably wrong rather than merely unusual.
final class MutatingDe1ImageHeaderProfile
    implements FirmwareImageHeaderProfile {
  int calls = 0;

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.de1;

  @override
  String get imageFormat => syntheticDe1ImageFormat;

  @override
  void validateImageHeader(Uint8List image) {
    calls++;
    _requireMarker(image, syntheticDe1ImageMarker, 'de1');
    image[0] ^= 0xff;
    image[image.length - 1] ^= 0xff;
  }
}

void _requireMarker(Uint8List image, List<int> marker, String family) {
  if (image.length < marker.length) {
    throw FirmwareImageHeaderRejected(
      'synthetic $family image is shorter than its public header',
    );
  }
  for (var index = 0; index < marker.length; index++) {
    if (image[index] != marker[index]) {
      throw FirmwareImageHeaderRejected(
        'synthetic $family image public header marker does not match',
      );
    }
  }
}

/// A DE1 profile that refuses every image with a message carrying a remote URL,
/// a credential and a control character, none of which may reach a result.
final class RejectingDe1ImageHeaderProfile
    implements FirmwareImageHeaderProfile {
  const RejectingDe1ImageHeaderProfile();

  @override
  FirmwareReleaseFamily get family => FirmwareReleaseFamily.de1;

  @override
  String get imageFormat => syntheticDe1ImageFormat;

  @override
  void validateImageHeader(
    Uint8List image,
  ) => throw const FirmwareImageHeaderRejected(
    'secret-token https://user:password@example.invalid/fw?signature=secret\n',
  );
}

enum SyntheticCompression {
  stored(0),
  deflate(8),
  bzip2(12);

  const SyntheticCompression(this.code);

  final int code;
}

/// One entry of a synthetic ZIP. Every field that a real writer derives is
/// overridable so a negative fixture can disagree with itself on purpose.
final class SyntheticEntry {
  const SyntheticEntry({
    required this.name,
    this.content = const [],
    this.compression = SyntheticCompression.deflate,
    this.flags = 0,
    this.unixMode,
    this.versionMadeBy = 20,
    this.crc32,
    this.declaredUncompressedSize,
    this.localCrc32,
    this.localDeclaredUncompressedSize,
    this.localSignature = 0x04034b50,
    this.zip64 = false,
    this.payload,
    this.spanPadding = 0,
    this.localExtra = const [],
    this.centralExtra = const [],
    this.comment = '',
  });

  final String name;
  final List<int> content;
  final SyntheticCompression compression;
  final int flags;
  final int? unixMode;
  final int versionMadeBy;
  final int? crc32;
  final int? declaredUncompressedSize;
  final int? localCrc32;
  final int? localDeclaredUncompressedSize;
  final int localSignature;
  final bool zip64;

  /// Raw (already compressed) payload, used to build an unreadable stream.
  final List<int>? payload;

  /// Bytes the entry declares beyond the payload it actually writes, so its
  /// span reaches into whatever follows it in the archive.
  final int spanPadding;

  /// Raw extra-field bytes of the local header, framed or not.
  final List<int> localExtra;

  /// Raw extra-field bytes of the central directory entry, framed or not.
  final List<int> centralExtra;

  /// Raw central directory entry comment.
  final String comment;
}

/// A framed, non-ZIP64 extra field shaped like the extended timestamp an
/// ordinary ZIP writer emits.
const List<int> producerTimestampExtra = [
  0x55,
  0x54,
  0x05,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
];

/// Extra bytes that declare a field size longer than the bytes present, so the
/// framing itself is malformed.
const List<int> malformedExtra = [0x55, 0x54, 0x20, 0x00, 0x00, 0x00];

/// A ZIP64 extra field, which the firmware package subset does not allow.
List<int> zip64ExtraField({int uncompressedSize = 0, int compressedSize = 0}) =>
    _zip64Extra(uncompressedSize, compressedSize);

/// ZIP64 end-of-central-directory locator bytes.
const List<int> zip64EndOfCentralDirectoryLocator = [
  0x50,
  0x4b,
  0x06,
  0x07,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
];

/// Raw deflate that emits [contentLength] bytes of benign stored data and then
/// declares an invalid final block, so a complete inflation reaches a malformed
/// tail only after the declared content has been produced.
Uint8List deflatedWithMalformedTail(int contentLength) {
  final out = BytesBuilder();
  var remaining = contentLength;
  while (remaining > 0) {
    final size = remaining > 0xffff ? 0xffff : remaining;
    remaining -= size;
    out.addByte(0x00);
    out.addByte(size & 0xff);
    out.addByte((size >> 8) & 0xff);
    out.addByte(~size & 0xff);
    out.addByte((~size >> 8) & 0xff);
    out.add(Uint8List(size)..fillRange(0, size, 0x41));
  }
  out.addByte(0x07);
  return out.takeBytes();
}

Uint8List buildSyntheticArchive(
  List<SyntheticEntry> entries, {
  bool trailingBytes = false,
  bool duplicateEndOfCentralDirectory = false,
  int? entryCountOverride,
  int prefixLength = 0,
  bool zip64EndOfCentralDirectory = false,
}) {
  final local = BytesBuilder();
  final central = BytesBuilder();
  final localOffsets = <int>[];
  final directoryData =
      <
        ({
          SyntheticEntry entry,
          int crc,
          int size,
          int compressedSize,
          int offset,
        })
      >[];

  for (final entry in entries) {
    localOffsets.add(local.length);
    final payload = entry.payload != null
        ? Uint8List.fromList(entry.payload!)
        : _compress(entry);
    final compressedSize = payload.length + entry.spanPadding;
    final crc = entry.crc32 ?? getCrc32(entry.content);
    final size = entry.declaredUncompressedSize ?? entry.content.length;
    final localCrc = entry.localCrc32 ?? crc;
    final localSize = entry.localDeclaredUncompressedSize ?? size;
    final nameBytes = utf8.encode(entry.name);
    final extra = entry.zip64
        ? _zip64Extra(size, payload.length)
        : entry.localExtra;

    _addUint32(local, entry.localSignature);
    _addUint16(local, 20);
    _addUint16(local, entry.flags);
    _addUint16(local, entry.compression.code);
    _addUint16(local, 0);
    _addUint16(local, 0);
    _addUint32(local, localCrc);
    _addUint32(local, entry.zip64 ? 0xffffffff : compressedSize);
    _addUint32(local, entry.zip64 ? 0xffffffff : localSize);
    _addUint16(local, nameBytes.length);
    _addUint16(local, extra.length);
    local.add(nameBytes);
    local.add(extra);
    local.add(payload);
    directoryData.add((
      entry: entry,
      crc: crc,
      size: size,
      compressedSize: compressedSize,
      offset: prefixLength + localOffsets.last,
    ));
  }

  final directoryOffset = prefixLength + local.length;
  for (final data in directoryData) {
    final nameBytes = utf8.encode(data.entry.name);
    final extra = data.entry.zip64
        ? _zip64Extra(data.size, data.compressedSize)
        : data.entry.centralExtra;
    final comment = utf8.encode(data.entry.comment);
    _addUint32(central, 0x02014b50);
    _addUint16(central, data.entry.versionMadeBy);
    _addUint16(central, 20);
    _addUint16(central, data.entry.flags);
    _addUint16(central, data.entry.compression.code);
    _addUint16(central, 0);
    _addUint16(central, 0);
    _addUint32(central, data.crc);
    _addUint32(central, data.entry.zip64 ? 0xffffffff : data.compressedSize);
    _addUint32(central, data.entry.zip64 ? 0xffffffff : data.size);
    _addUint16(central, nameBytes.length);
    _addUint16(central, extra.length);
    _addUint16(central, comment.length);
    _addUint16(central, 0);
    _addUint16(central, 0);
    _addUint32(central, (data.entry.unixMode ?? 0) << 16);
    _addUint32(central, data.offset);
    central.add(nameBytes);
    central.add(extra);
    central.add(comment);
  }

  final directory = central.takeBytes();
  final count = entryCountOverride ?? entries.length;
  final end = BytesBuilder();
  _addUint32(end, 0x06054b50);
  _addUint16(end, 0);
  _addUint16(end, 0);
  _addUint16(end, count);
  _addUint16(end, count);
  _addUint32(end, directory.length);
  _addUint32(end, directoryOffset);
  _addUint16(end, 0);
  final endBytes = end.takeBytes();

  final out = BytesBuilder();
  out.add(List<int>.filled(prefixLength, 0));
  out.add(local.takeBytes());
  out.add(directory);
  if (zip64EndOfCentralDirectory) {
    out.add(_zip64EndRecord(directoryOffset, directory.length, entries.length));
    out.add(zip64EndOfCentralDirectoryLocator);
  }
  out.add(endBytes);
  if (duplicateEndOfCentralDirectory) out.add(endBytes);
  if (trailingBytes) out.add(const [0, 0, 0, 0]);
  return out.takeBytes();
}

Uint8List _compress(SyntheticEntry entry) => switch (entry.compression) {
  SyntheticCompression.stored => Uint8List.fromList(entry.content),
  SyntheticCompression.deflate => Uint8List.fromList(
    ZLibCodec(raw: true).encode(entry.content),
  ),
  SyntheticCompression.bzip2 => Uint8List.fromList(entry.content),
};

List<int> _zip64EndRecord(int directoryOffset, int directorySize, int count) =>
    [
      0x50,
      0x4b,
      0x06,
      0x06,
      ..._uint64Bytes(44),
      ..._uint16Bytes(45),
      ..._uint16Bytes(45),
      ..._uint32Bytes(0),
      ..._uint32Bytes(0),
      ..._uint64Bytes(count),
      ..._uint64Bytes(count),
      ..._uint64Bytes(directorySize),
      ..._uint64Bytes(directoryOffset),
    ];

List<int> _uint32Bytes(int value) => [
  value & 0xff,
  (value >> 8) & 0xff,
  (value >> 16) & 0xff,
  (value >> 24) & 0xff,
];

List<int> _zip64Extra(int size, int compressedSize) => [
  ..._uint16Bytes(0x0001),
  ..._uint16Bytes(16),
  ..._uint64Bytes(size),
  ..._uint64Bytes(compressedSize),
];

List<int> _uint16Bytes(int value) => [value & 0xff, (value >> 8) & 0xff];

List<int> _uint64Bytes(int value) => [
  for (var shift = 0; shift < 64; shift += 8) (value >> shift) & 0xff,
];

void _addUint16(BytesBuilder builder, int value) =>
    builder.add(_uint16Bytes(value));

void _addUint32(BytesBuilder builder, int value) => builder.add([
  value & 0xff,
  (value >> 8) & 0xff,
  (value >> 16) & 0xff,
  (value >> 24) & 0xff,
]);

/// A coherent synthetic firmware package: one image, one root manifest, one
/// descriptor and the matching candidate.
final class SyntheticPackage {
  SyntheticPackage({
    this.family = 'de1',
    this.channel = 'stable',
    this.releaseVersion = '1.2.3',
    this.imagePath = syntheticImagePath,
    Uint8List? imageBytes,
    SyntheticCompression compression = SyntheticCompression.deflate,
    List<SyntheticEntry> Function(
      Uint8List imageBytes,
      Map<String, Object?> manifestJson,
    )?
    entries,
    List<SyntheticEntry> extraEntries = const [],
    Map<String, Object?>? archiveManifestJson,
    Map<String, Object?>? descriptorManifestJson,
    int? manifestImageByteLength,
    String? manifestImageSha256,
    int? archiveByteLengthClaim,
    String? archiveSha256Claim,
    bool trailingBytes = false,
    bool duplicateEndOfCentralDirectory = false,
    bool zip64EndOfCentralDirectory = false,
    int? entryCountOverride,
    int prefixLength = 0,
    Uri? archiveUrl,
  }) : imageBytes = imageBytes ?? syntheticImage(family) {
    final manifest = <String, Object?>{
      'schemaVersion': 1,
      'artifacts': [
        <String, Object?>{
          ...validArtifactJson(
            family: family,
            channel: channel,
            imagePath: imagePath,
          ),
          'byteLength': manifestImageByteLength ?? this.imageBytes.length,
          'sha256': manifestImageSha256 ?? syntheticSha256(this.imageBytes),
        },
      ],
    };
    final embeddedManifest = archiveManifestJson ?? manifest;
    final builtEntries =
        entries?.call(this.imageBytes, embeddedManifest) ??
        [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(embeddedManifest)),
          ),
          SyntheticEntry(
            name: imagePath,
            content: this.imageBytes,
            compression: compression,
          ),
          ...extraEntries,
        ];
    archiveBytes = buildSyntheticArchive(
      builtEntries,
      trailingBytes: trailingBytes,
      duplicateEndOfCentralDirectory: duplicateEndOfCentralDirectory,
      entryCountOverride: entryCountOverride,
      prefixLength: prefixLength,
      zip64EndOfCentralDirectory: zip64EndOfCentralDirectory,
    );

    final tag = '$family-$channel-v$releaseVersion';
    descriptorJson = <String, Object?>{
      'schemaVersion': 1,
      'releaseTag': tag,
      'machineFamily': family,
      'channel': channel,
      'releaseVersion': releaseVersion,
      'archive': <String, Object?>{
        'fileName': 'firmware-$tag.zip',
        'byteLength': archiveByteLengthClaim ?? archiveBytes.length,
        'sha256': archiveSha256Claim ?? syntheticSha256(archiveBytes),
      },
      'manifest': descriptorManifestJson ?? embeddedManifest,
    };
    descriptor = FirmwareReleaseDescriptor.fromJson(
      descriptorJson,
      imageFormatProfiles: provisionalImageFormatProfiles,
    );
    candidate = FirmwareReleaseCandidate(
      repository: syntheticFirmwareRepository,
      releaseId: 4242,
      releaseTag: tag,
      releaseVersion: descriptor.releaseVersion,
      isPrerelease: descriptor.channel.isPrerelease,
      descriptorAssetId: 4243,
      descriptorUrl: Uri.https(
        'github.com',
        '/$syntheticFirmwareRepository/releases/download/$tag/'
            'firmware-$tag.json',
      ),
      descriptorByteLength: utf8.encode(jsonEncode(descriptorJson)).length,
      descriptorSha256: syntheticSha256(
        utf8.encode(jsonEncode(descriptorJson)),
      ),
      archiveAssetId: 4244,
      archiveUrl:
          archiveUrl ??
          Uri.https(
            'github.com',
            '/$syntheticFirmwareRepository/releases/download/$tag/'
                'firmware-$tag.zip',
          ),
      archiveByteLength: descriptor.archive.byteLength,
      archiveSha256: descriptor.archive.sha256,
      descriptor: descriptor,
    );
  }

  final String family;
  final String channel;
  final String releaseVersion;
  final String imagePath;
  final Uint8List imageBytes;
  late final Map<String, Object?> descriptorJson;
  late final Uint8List archiveBytes;
  late final FirmwareReleaseDescriptor descriptor;
  late final FirmwareReleaseCandidate candidate;

  /// The descriptor of this package, unchanged, with a candidate that claims
  /// something different about the archive it points at.
  FirmwareReleaseCandidate candidateWith({
    int? archiveByteLength,
    String? archiveSha256,
    Uri? archiveUrl,
    String? releaseTag,
  }) => FirmwareReleaseCandidate(
    repository: candidate.repository,
    releaseId: candidate.releaseId,
    releaseTag: releaseTag ?? candidate.releaseTag,
    releaseVersion: candidate.releaseVersion,
    isPrerelease: candidate.isPrerelease,
    descriptorAssetId: candidate.descriptorAssetId,
    descriptorUrl: candidate.descriptorUrl,
    descriptorByteLength: candidate.descriptorByteLength,
    descriptorSha256: candidate.descriptorSha256,
    archiveAssetId: candidate.archiveAssetId,
    archiveUrl: archiveUrl ?? candidate.archiveUrl,
    archiveByteLength: archiveByteLength ?? candidate.archiveByteLength,
    archiveSha256: archiveSha256 ?? candidate.archiveSha256,
    descriptor: descriptor,
  );
}

FirmwarePackageAcquirer syntheticAcquirer({
  http.Client? client,
  FirmwarePackageLimits limits = const FirmwarePackageLimits(),
  List<FirmwareImageHeaderProfile> headerProfiles =
      syntheticImageHeaderProfiles,
}) => FirmwarePackageAcquirer(
  client:
      client ??
      MockClient.streaming(
        (request, _) async =>
            throw StateError('package verification must not request $request'),
      ),
  limits: limits,
  imageFormatProfiles: provisionalImageFormatProfiles,
  imageHeaderProfiles: headerProfiles,
);

/// A controlled, offline release-asset server.
final class SyntheticArchiveServer {
  SyntheticArchiveServer({List<int> body = const []})
    : body = Uint8List.fromList(body);

  Uint8List body;
  final requests = <http.BaseRequest>[];
  http.StreamedResponse Function(http.BaseRequest request)? respond;

  static const Set<String> credentialHeaders = {
    'authorization',
    'cookie',
    'proxy-authorization',
  };

  late final http.Client client = MockClient.streaming((request, _) async {
    requests.add(request);
    final custom = respond;
    if (custom != null) return custom(request);
    return http.StreamedResponse(
      Stream.value(body),
      200,
      contentLength: body.length,
      headers: const {'content-type': 'application/octet-stream'},
    );
  });
}

Future<void> waitForRequest(SyntheticArchiveServer server) async {
  for (var attempt = 0; attempt < 200 && server.requests.isEmpty; attempt++) {
    await Future<void>.delayed(Duration.zero);
  }
}
