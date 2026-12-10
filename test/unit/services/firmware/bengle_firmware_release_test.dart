import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/firmware/bengle_firmware_release.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'package_fixtures.dart';

const String releaseRepository = 'decentespresso/decent-firmware';
const String releaseSourceRepository = 'decentespresso/bengle';
const String releaseSourceCommit = '0123456789abcdef0123456789abcdef01234567';
const String releaseImagePath = 'images/main-cpu-image.bin';

const int releaseMarker = 0xBE100001;

/// The producer ORs its compression flag into the marker; only the exact word
/// is the compressed application marker.
const int releaseCompressedMarker = 0xBE1C0001;
const int releaseCompressionFlag = 0x000C0000;

/// The image-scoped checksum the format defines over a byte range.
int checksumOf(List<int> bytes, [int start = 0, int? end]) {
  var chk1 = 0;
  var chk2 = 0;
  for (var index = start; index < (end ?? bytes.length); index++) {
    chk1 = (chk1 + bytes[index] + 1) & 0xFFFF;
    chk2 = (chk2 + chk1) & 0xFFFF;
  }
  return (chk1 << 16) | chk2;
}

/// One synthetic Bengle application image whose internals a negative fixture
/// overrides one at a time.
final class ReleaseImage {
  ReleaseImage({
    this.bodyByteCount = 4096,
    this.cpuByteCount = 2048,
    this.bleByteCount = 1024,
    int version = 478,
    this.boardMarker = releaseMarker,
    int? checkSum,
    int? headerSum,
    int unusedChecksumValue = 0,
    int? corruptPayloadOffset,
    int trailingByteCount = 0,
    int? truncateTo,
  }) {
    final blockCount = (bodyByteCount + 1023) >> 10;
    final payload = Uint8List(blockCount * 1024);
    for (var index = 0; index < payload.length; index++) {
      payload[index] = (index * 31 + 7) & 0xff;
    }

    final table = Uint8List(1008 * 4);
    final tableView = ByteData.sublistView(table);
    for (var block = 0; block < blockCount; block++) {
      tableView.setUint32(
        block * 4,
        checksumOf(payload, block * 1024, block * 1024 + 1024),
        Endian.little,
      );
    }
    for (var entry = blockCount; entry < 1008; entry++) {
      tableView.setUint32(entry * 4, unusedChecksumValue, Endian.little);
    }

    final domain = <int>[...table, ...payload];
    final header = ByteData(64);
    header.setUint32(0, checkSum ?? checksumOf(domain), Endian.little);
    header.setUint32(4, boardMarker, Endian.little);
    header.setUint32(8, version, Endian.little);
    header.setUint32(12, bodyByteCount, Endian.little);
    header.setUint32(16, cpuByteCount, Endian.little);
    header.setUint32(20, bleByteCount, Endian.little);
    header.setUint32(24, 0x1234ABCD, Endian.little);
    for (var index = 0; index < 32; index++) {
      header.setUint8(28 + index, 0x40 + index);
    }
    final headerBytes = header.buffer.asUint8List();
    header.setUint32(
      60,
      headerSum ?? checksumOf(headerBytes, 0, 60),
      Endian.little,
    );

    final built = Uint8List.fromList([
      ...headerBytes,
      ...table,
      ...payload,
      ...List<int>.filled(trailingByteCount, 0),
    ]);
    if (corruptPayloadOffset != null) {
      built[4096 + corruptPayloadOffset] ^= 0xff;
    }
    final length = truncateTo ?? built.length;
    bytes = length == built.length ? built : built.sublist(0, length);
  }

  final int bodyByteCount;
  final int cpuByteCount;
  final int bleByteCount;
  final int boardMarker;
  late final Uint8List bytes;

  Map<String, Object?> get headerJson => <String, Object?>{
    'expectedHeaderBoardMarker': boardMarker,
    'expectedBodyByteCount': bodyByteCount,
    'expectedCpuByteCount': cpuByteCount,
    'expectedBleByteCount': bleByteCount,
  };
}

/// One synthetic compressed (MS24) image: the stored body is the compressed
/// stream, so the declared CPU and BLE sizes are decoded sizes that exceed it.
ReleaseImage compressedReleaseImage({
  int bodyByteCount = 2048,
  int cpuByteCount = 8192,
  int bleByteCount = 4096,
  int version = 478,
}) => ReleaseImage(
  bodyByteCount: bodyByteCount,
  cpuByteCount: cpuByteCount,
  bleByteCount: bleByteCount,
  version: version,
  boardMarker: releaseCompressedMarker,
);

/// One coherent synthetic Bengle release: image, root manifest, descriptor and
/// the candidate a caller holds after a check.
final class ReleasePackage {
  ReleasePackage({
    ReleaseImage? image,
    Map<String, Object?>? headerJson,
    this.releaseVersion = '1.0.0',
    this.channel = FirmwareReleaseChannel.nightly,
    this.releaseId = 7001,
    int? imageByteLength,
    String? imageSha256,
    Map<String, Object?>? readback,
    bool omitReadback = false,
    List<Map<String, Object?>>? restrictions,
  }) {
    final built = image ?? ReleaseImage();
    imageBytes = built.bytes;
    final artifactHeader = headerJson ?? built.headerJson;
    final artifact = <String, Object?>{
      'id': 'bengle-${channel.wireName}-main-cpu',
      'machineFamily': 'bengle',
      'channel': channel.wireName,
      'supportedModels': const ['Bengle'],
      'build': 478,
      'versionLabel': '478',
      'imageFormat': bengleFirmwareImageFormat,
      'imageVariant': 'normal-application',
      'imagePath': releaseImagePath,
      'byteLength': imageByteLength ?? imageBytes.length,
      'sha256': imageSha256 ?? sha256Of(imageBytes),
      'releaseNotes': 'Synthetic published release.',
      'source': <String, Object?>{
        'repository': releaseSourceRepository,
        'commit': releaseSourceCommit,
        if (!omitReadback)
          'readback':
              readback ?? <String, Object?>{'sha7': '0123456', 'dirty': false},
      },
      'header': artifactHeader,
      if (restrictions != null)
        'compatibility': <String, Object?>{'restrictions': restrictions},
    };
    manifestJson = <String, Object?>{
      'schemaVersion': 1,
      'artifacts': [artifact],
    };
    archiveBytes = buildSyntheticArchive([
      SyntheticEntry(
        name: 'manifest.json',
        content: utf8.encode(jsonEncode(manifestJson)),
      ),
      SyntheticEntry(name: releaseImagePath, content: imageBytes),
    ]);

    tag = 'bengle-${channel.wireName}-v$releaseVersion';
    descriptorJson = <String, Object?>{
      'schemaVersion': 1,
      'releaseTag': tag,
      'machineFamily': 'bengle',
      'channel': channel.wireName,
      'releaseVersion': releaseVersion,
      'archive': <String, Object?>{
        'fileName': 'firmware-$tag.zip',
        'byteLength': archiveBytes.length,
        'sha256': sha256Of(archiveBytes),
      },
      'manifest': manifestJson,
    };
    descriptor = FirmwareReleaseDescriptor.fromJson(
      descriptorJson,
      imageFormatProfiles: const [BengleFirmwareImageFormatProfile()],
    );
    descriptorBytes = utf8.encode(jsonEncode(descriptorJson));
    candidate = FirmwareReleaseCandidate(
      repository: releaseRepository,
      releaseId: releaseId,
      releaseTag: tag,
      releaseVersion: descriptor.releaseVersion,
      isPrerelease: channel.isPrerelease,
      descriptorAssetId: releaseId + 1,
      descriptorUrl: descriptorUrlFor(tag),
      descriptorByteLength: descriptorBytes.length,
      descriptorSha256: sha256Of(descriptorBytes),
      archiveAssetId: releaseId + 2,
      archiveUrl: archiveUrlFor(tag),
      archiveByteLength: descriptor.archive.byteLength,
      archiveSha256: descriptor.archive.sha256,
      descriptor: descriptor,
    );
  }

  final String releaseVersion;
  final FirmwareReleaseChannel channel;
  final int releaseId;
  late final Uint8List imageBytes;
  late final Map<String, Object?> manifestJson;
  late final Uint8List archiveBytes;
  late final String tag;
  late final Map<String, Object?> descriptorJson;
  late final FirmwareReleaseDescriptor descriptor;
  late final List<int> descriptorBytes;
  late final FirmwareReleaseCandidate candidate;

  Uri get descriptorUrl => descriptorUrlFor(tag);

  Uri get archiveUrl => archiveUrlFor(tag);
}

String sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

Uri descriptorUrlFor(String tag) => Uri.https(
  'github.com',
  '/$releaseRepository/releases/download/$tag/firmware-$tag.json',
);

Uri archiveUrlFor(String tag) => Uri.https(
  'github.com',
  '/$releaseRepository/releases/download/$tag/firmware-$tag.zip',
);

/// A controlled GitHub release listing and asset server for the published
/// firmware streams.
final class ReleaseSource {
  ReleaseSource(List<ReleasePackage> packages) : _packages = [...packages];

  final List<ReleasePackage> _packages;
  final requests = <http.BaseRequest>[];
  final archiveRequests = <http.BaseRequest>[];
  bool listingDisabled = false;

  void publish(ReleasePackage package) => _packages.add(package);

  List<Map<String, Object?>> listing() => [
    for (final package in _packages)
      {
        'id': package.releaseId,
        'tag_name': package.tag,
        'draft': false,
        'prerelease': package.channel.isPrerelease,
        'assets': [
          {
            'id': package.releaseId + 1,
            'name': 'firmware-${package.tag}.json',
            'browser_download_url': package.descriptorUrl.toString(),
          },
          {
            'id': package.releaseId + 2,
            'name': 'firmware-${package.tag}.zip',
            'browser_download_url': package.archiveUrl.toString(),
          },
        ],
      },
  ];

  late final http.Client client = MockClient.streaming((request, _) async {
    requests.add(request);
    if (listingDisabled) {
      throw StateError('the source must not read the release listing here');
    }
    final url = request.url;
    if (url.host == 'api.github.com' && url.path.endsWith('/releases')) {
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(listing()))),
        200,
      );
    }
    final segments = url.pathSegments;
    if (segments.length == 6 &&
        segments[2] == 'releases' &&
        segments[3] == 'download') {
      for (final package in _packages) {
        if (package.tag != segments[4]) continue;
        if (segments[5].endsWith('.json')) {
          return http.StreamedResponse(
            Stream.value(package.descriptorBytes),
            200,
          );
        }
        archiveRequests.add(request);
        return http.StreamedResponse(
          Stream.value(package.archiveBytes),
          200,
          contentLength: package.archiveBytes.length,
        );
      }
    }
    return http.StreamedResponse(Stream.value(const []), 404);
  });
}

http.Client unusedClient() => MockClient.streaming(
  (request, _) async =>
      throw StateError('the source must not request ${request.url}'),
);

void main() {
  group('BengleFirmwareImageHeader', () {
    test('accepts a complete, verifiable raw image', () {
      final image = ReleaseImage();

      final header = BengleFirmwareImageHeader.verify(image.bytes);

      expect(header.boardMarker, releaseMarker);
      expect(header.isCompressed, isFalse);
      expect(header.bodyByteCount, image.bodyByteCount);
      expect(header.cpuByteCount, image.cpuByteCount);
      expect(header.bleByteCount, image.bleByteCount);
      expect(header.version, 478);
    });

    test(
      'accepts the exact compressed marker with its decoded segment sizes',
      () {
        final image = compressedReleaseImage();

        final header = BengleFirmwareImageHeader.verify(image.bytes);

        expect(header.boardMarker, releaseCompressedMarker);
        expect(header.isCompressed, isTrue);
        expect(header.bodyByteCount, 2048);
        expect(header.cpuByteCount, 8192);
        expect(header.bleByteCount, 4096);
        expect(header.imageByteCount, 4096 + 2048);
        expect(
          header.cpuByteCount + header.bleByteCount,
          greaterThan(header.bodyByteCount),
        );
      },
    );

    test('rejects a marker that only matches a mask or another family', () {
      final cases = <String, int>{
        'one flag bit of the compression flag': releaseMarker | 0x00040000,
        'the other flag bit': releaseMarker | 0x00080000,
        'another family with the compression flag':
            0xDE100001 | releaseCompressionFlag,
        'the flag without the raw marker': releaseCompressionFlag,
      };
      for (final entry in cases.entries) {
        expect(
          () => BengleFirmwareImageHeader.verify(
            ReleaseImage(boardMarker: entry.value).bytes,
          ),
          throwsA(
            isA<FirmwareImageHeaderRejected>().having(
              (error) => error.message,
              'message',
              contains('application marker'),
            ),
          ),
          reason: entry.key,
        );
      }
    });

    test('holds a compressed image to its decoded size bounds', () {
      final cases = <String, ReleaseImage>{
        'decoded cpu above the individual cap': compressedReleaseImage(
          cpuByteCount: 1024 * 512,
        ),
        'unaligned decoded cpu': compressedReleaseImage(cpuByteCount: 8191),
        'zero decoded ble': compressedReleaseImage(bleByteCount: 0),
        'unaligned decoded ble': compressedReleaseImage(bleByteCount: 1023),
        'decoded segments above the inflated payload ceiling':
            compressedReleaseImage(bleByteCount: 6 * 1024 * 1024),
      };
      for (final entry in cases.entries) {
        expect(
          () => BengleFirmwareImageHeader.verify(entry.value.bytes),
          throwsA(isA<FirmwareImageHeaderRejected>()),
          reason: entry.key,
        );
      }
    });

    test('holds a compressed image to its stored geometry and checksums', () {
      expect(
        () => BengleFirmwareImageHeader.verify(
          ReleaseImage(
            boardMarker: releaseCompressedMarker,
            bodyByteCount: 2048,
            cpuByteCount: 8192,
            bleByteCount: 4096,
            trailingByteCount: 1,
          ).bytes,
        ),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('but its declared body needs'),
          ),
        ),
      );
      expect(
        () => BengleFirmwareImageHeader.verify(
          ReleaseImage(
            boardMarker: releaseCompressedMarker,
            bodyByteCount: 2048,
            cpuByteCount: 8192,
            bleByteCount: 4096,
            corruptPayloadOffset: 8,
          ).bytes,
        ),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('block checksum 0'),
          ),
        ),
      );
    });

    test('rejects an image whose block checksum does not match', () {
      final image = ReleaseImage(corruptPayloadOffset: 16);

      expect(
        () => BengleFirmwareImageHeader.verify(image.bytes),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('block checksum 0'),
          ),
        ),
      );
    });

    test('rejects an image whose image-wide checksum does not match', () {
      final image = ReleaseImage(checkSum: 0x00000001);

      expect(
        () => BengleFirmwareImageHeader.verify(image.bytes),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('image checksum'),
          ),
        ),
      );
    });

    test('rejects an image whose header checksum does not match', () {
      final image = ReleaseImage(headerSum: 0x00000001);

      expect(
        () => BengleFirmwareImageHeader.verify(image.bytes),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('header checksum'),
          ),
        ),
      );
    });

    test('rejects a non-zero unused checksum entry', () {
      final image = ReleaseImage(unusedChecksumValue: 0x00000007);

      expect(
        () => BengleFirmwareImageHeader.verify(image.bytes),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('unused checksum entry 4'),
          ),
        ),
      );
    });

    test('rejects bytes outside the declared block grid', () {
      expect(
        () => BengleFirmwareImageHeader.verify(
          ReleaseImage(trailingByteCount: 1).bytes,
        ),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('but its declared body needs'),
          ),
        ),
      );
      expect(
        () => BengleFirmwareImageHeader.verify(
          ReleaseImage(truncateTo: 5000).bytes,
        ),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('but its declared body needs'),
          ),
        ),
      );
    });

    test('rejects size fields the format does not allow', () {
      final cases = <String, ReleaseImage>{
        'zero body': ReleaseImage(bodyByteCount: 0),
        'body that fits the format but makes the image too large for upload':
            ReleaseImage(
              bodyByteCount: 1024 * 960,
              cpuByteCount: 32,
              bleByteCount: 32,
            ),
        'unaligned cpu': ReleaseImage(cpuByteCount: 2049),
        'cpu above the wall': ReleaseImage(
          bodyByteCount: 1024 * 900,
          cpuByteCount: 1024 * 384 + 32,
          bleByteCount: 32,
        ),
        'zero ble': ReleaseImage(bleByteCount: 0),
        'unaligned ble': ReleaseImage(bleByteCount: 1023),
        'segments beyond the body': ReleaseImage(
          bodyByteCount: 2048,
          cpuByteCount: 1024,
          bleByteCount: 1024 + 32,
        ),
      };
      for (final entry in cases.entries) {
        expect(
          () => BengleFirmwareImageHeader.verify(entry.value.bytes),
          throwsA(isA<FirmwareImageHeaderRejected>()),
          reason: entry.key,
        );
      }
    });

    test('rejects an image shorter than its header region', () {
      expect(
        () => BengleFirmwareImageHeader.verify(Uint8List(4095)),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('4 KiB header and checksum region'),
          ),
        ),
      );
    });
  });

  group('BengleFirmwareImageFormatProfile', () {
    test('accepts the published header and readback vocabulary', () {
      final package = ReleasePackage();

      expect(package.descriptor.manifest.artifact.imageFormat, 'bengle');
      expect(
        package.descriptor.manifest.artifact.header.keys.toSet(),
        bengleFirmwareHeaderKeys,
      );
    });

    test('rejects a header block outside the published vocabulary', () {
      final cases = <String, Map<String, Object?>>{
        'extra key': {...ReleaseImage().headerJson, 'expectedVersion': 478},
        'missing key': {...ReleaseImage().headerJson}
          ..remove('expectedBleByteCount'),
        'wrong marker': {
          ...ReleaseImage().headerJson,
          'expectedHeaderBoardMarker': 0xDE100001,
        },
        'mask-only marker': {
          ...ReleaseImage().headerJson,
          'expectedHeaderBoardMarker': releaseMarker | 0x00040000,
        },
        'another family with the compression flag': {
          ...ReleaseImage().headerJson,
          'expectedHeaderBoardMarker': 0xDE100001 | releaseCompressionFlag,
        },
        'non-numeric body': {
          ...ReleaseImage().headerJson,
          'expectedBodyByteCount': '4096',
        },
        'zero cpu': {...ReleaseImage().headerJson, 'expectedCpuByteCount': 0},
        'unaligned ble': {
          ...ReleaseImage().headerJson,
          'expectedBleByteCount': 1000,
        },
        'segments beyond the body': {
          ...ReleaseImage().headerJson,
          'expectedCpuByteCount': 3072,
          'expectedBleByteCount': 2048,
        },
      };
      for (final entry in cases.entries) {
        expect(
          () => ReleasePackage(headerJson: entry.value),
          throwsA(isA<FirmwareReleaseFormatException>()),
          reason: entry.key,
        );
      }
    });

    test('accepts the exact compressed marker in a declared header', () {
      final package = ReleasePackage(image: compressedReleaseImage());
      final artifact = package.descriptor.manifest.artifact;

      expect(
        artifact.header['expectedHeaderBoardMarker'],
        releaseCompressedMarker,
      );
      expect(artifact.compatibilityRestrictions, isNull);
      expect(bengleArtifactRequiresMs24(artifact), isTrue);
    });

    test('holds declared decoded sizes to their own bounds', () {
      final cases = <String, Map<String, Object?>>{
        'decoded cpu above the individual cap': {
          ...compressedReleaseImage().headerJson,
          'expectedCpuByteCount': 1024 * 512,
        },
        'unaligned decoded cpu': {
          ...compressedReleaseImage().headerJson,
          'expectedCpuByteCount': 8191,
        },
        'zero decoded ble': {
          ...compressedReleaseImage().headerJson,
          'expectedBleByteCount': 0,
        },
        'decoded segments above the inflated payload ceiling': {
          ...compressedReleaseImage().headerJson,
          'expectedBleByteCount': 6 * 1024 * 1024,
        },
      };
      for (final entry in cases.entries) {
        expect(
          () => ReleasePackage(headerJson: entry.value),
          throwsA(isA<FirmwareReleaseFormatException>()),
          reason: entry.key,
        );
      }
    });

    test('requires clean source readback of the commit prefix', () {
      final cases = <String, Map<String, Object?>?>{
        'wrong prefix': {'sha7': '0123457', 'dirty': false},
        'short prefix': {'sha7': '012345', 'dirty': false},
        'dirty source': {'sha7': '0123456', 'dirty': true},
        'unknown field': {'sha7': '0123456', 'dirty': false, 'branch': 'main'},
      };
      expect(
        () => ReleasePackage(omitReadback: true),
        throwsA(
          isA<FirmwareReleaseFormatException>().having(
            (error) => error.reason,
            'reason',
            FirmwareReleaseRejection.invalidSourceReadback,
          ),
        ),
        reason: 'absent',
      );
      for (final entry in cases.entries) {
        expect(
          () => ReleasePackage(readback: entry.value),
          throwsA(
            isA<FirmwareReleaseFormatException>().having(
              (error) => error.reason,
              'reason',
              FirmwareReleaseRejection.invalidSourceReadback,
            ),
          ),
          reason: entry.key,
        );
      }
    });

    test('refuses a compatibility restriction it has no evidence for', () {
      expect(
        () => ReleasePackage(
          restrictions: const [
            {'code': 'requires_bootloader', 'reason': 'Needs a newer image. '},
          ],
        ),
        throwsA(
          isA<FirmwareReleaseFormatException>().having(
            (error) => error.reason,
            'reason',
            FirmwareReleaseRejection.invalidCompatibilityRestrictions,
          ),
        ),
      );
    });

    test('admits only the ms24 bootloader restriction code', () {
      final package = ReleasePackage(
        image: compressedReleaseImage(),
        restrictions: const [
          {
            'code': bengleMs24BootloaderRestrictionCode,
            'reason': 'Needs an MS24 bootloader. ',
          },
        ],
      );

      expect(
        package
            .descriptor
            .manifest
            .artifact
            .compatibilityRestrictions!
            .single
            .code,
        'bengle_ms24_bootloader',
      );
      expect(
        () => ReleasePackage(
          image: compressedReleaseImage(),
          restrictions: const [
            {
              'code': bengleMs24BootloaderRestrictionCode,
              'reason': 'Needs an MS24 bootloader. ',
            },
            {'code': 'requires_bootloader', 'reason': 'Needs a newer image. '},
          ],
        ),
        throwsA(
          isA<FirmwareReleaseFormatException>().having(
            (error) => error.reason,
            'reason',
            FirmwareReleaseRejection.invalidCompatibilityRestrictions,
          ),
        ),
      );
    });
  });

  group('bengleArtifactRequiresMs24', () {
    test('answers from the exact marker the artifact states', () {
      final raw = ReleasePackage().descriptor.manifest.artifact;
      final compressed = ReleasePackage(image: compressedReleaseImage())
          .descriptor
          .manifest
          .artifact;

      expect(bengleFirmwareCompressedBoardMarker, 0xBE1C0001);
      expect(bengleFirmwareBoardMarker, releaseMarker);
      expect(bengleArtifactRequiresMs24(raw), isFalse);
      expect(bengleArtifactRequiresMs24(compressed), isTrue);
    });
  });

  group('check', () {
    test('answers with the newest release of the requested stream without '
        'downloading an archive', () async {
      final package = ReleasePackage();
      final source = ReleaseSource([package]);
      final release = BengleFirmwareRelease(client: source.client);

      final result = await release.check(
        family: FirmwareReleaseFamily.bengle,
        channel: FirmwareReleaseChannel.nightly,
      );

      expect(result.status, FirmwareReleaseCheckStatus.available);
      expect(result.candidate, isNotNull);
      expect(result.candidate!.releaseTag, package.tag);
      expect(result.candidate!.descriptorSha256, isNotNull);
      expect(source.archiveRequests, isEmpty);
    });

    test('keeps the stable and nightly streams separate', () async {
      final stable = ReleasePackage(
        channel: FirmwareReleaseChannel.stable,
        releaseVersion: '2.0.0',
      );
      final nightly = ReleasePackage(
        channel: FirmwareReleaseChannel.nightly,
        releaseVersion: '1.0.0',
        releaseId: 7004,
      );
      final source = ReleaseSource([stable, nightly]);
      final release = BengleFirmwareRelease(client: source.client);

      final stableCheck = await release.check(
        family: FirmwareReleaseFamily.bengle,
        channel: FirmwareReleaseChannel.stable,
      );
      final nightlyCheck = await release.check(
        family: FirmwareReleaseFamily.bengle,
        channel: FirmwareReleaseChannel.nightly,
      );

      expect(stableCheck.status, FirmwareReleaseCheckStatus.available);
      expect(nightlyCheck.status, FirmwareReleaseCheckStatus.available);
      expect(stableCheck.candidate!.releaseTag, stable.tag);
      expect(nightlyCheck.candidate!.releaseTag, nightly.tag);
      expect(source.archiveRequests, isEmpty);
    });

    test(
      'selects a release published after this instance was built without a pin',
      () async {
        final first = ReleasePackage();
        final source = ReleaseSource([first]);
        final release = BengleFirmwareRelease(client: source.client);

        final before = await release.check(
          family: FirmwareReleaseFamily.bengle,
          channel: FirmwareReleaseChannel.nightly,
        );
        expect(before.candidate!.releaseTag, first.tag);

        final next = ReleasePackage(releaseVersion: '2.0.0', releaseId: 7004);
        source.publish(next);

        final after = await release.check(
          family: FirmwareReleaseFamily.bengle,
          channel: FirmwareReleaseChannel.nightly,
        );

        expect(after.status, FirmwareReleaseCheckStatus.available);
        expect(after.candidate!.releaseTag, next.tag);
        expect(after.candidate!.releaseTag, isNot(first.tag));
        expect(source.archiveRequests, isEmpty);
      },
    );

    test(
      'refuses a family it does not serve without reading the source',
      () async {
        final source = ReleaseSource([ReleasePackage()])
          ..listingDisabled = true;
        final release = BengleFirmwareRelease(client: source.client);

        final de1 = await release.check(
          family: FirmwareReleaseFamily.de1,
          channel: FirmwareReleaseChannel.stable,
        );

        expect(de1.status, FirmwareReleaseCheckStatus.failed);
        expect(de1.candidate, isNull);
        expect(de1.isComplete, isFalse);
        expect(de1.detail, startsWith('bengle_family:'));
        expect(source.requests, isEmpty);
      },
    );
  });

  group('acquire', () {
    Future<FirmwareReleaseCheck> check(
      BengleFirmwareRelease release, {
      FirmwareReleaseChannel channel = FirmwareReleaseChannel.nightly,
    }) => release.check(family: FirmwareReleaseFamily.bengle, channel: channel);

    test('acquires and verifies the exact published archive', () async {
      final package = ReleasePackage();
      final source = ReleaseSource([package]);
      final release = BengleFirmwareRelease(client: source.client);

      final candidate = (await check(release)).candidate;
      expect(candidate, isNotNull);
      expect(candidate!.releaseTag, package.tag);
      expect(candidate.archiveSha256, package.descriptor.archive.sha256);

      final result = await release.acquire(candidate: candidate);

      expect(result.status, FirmwarePackageStatus.verified);
      final verified = result.package!;
      expect(verified.candidate, same(candidate));
      expect(verified.copyImageBytes(), package.imageBytes);
      expect(verified.releaseTag, package.tag);
      expect(verified.family, FirmwareReleaseFamily.bengle);
      expect(verified.channel, FirmwareReleaseChannel.nightly);
      expect(verified.imageSha256, sha256Of(package.imageBytes));
      expect(verified.archiveByteLength, package.archiveBytes.length);
      expect(verified.archiveSha256, package.descriptor.archive.sha256);
      expect(verified.manifest.artifact.build, 478);
      expect(
        verified.manifest.artifact.imageVariant,
        FirmwareReleaseImageVariant.normalApplication,
      );
      expect(source.archiveRequests, hasLength(1));
    });

    test('rejects a candidate this instance never returned', () async {
      final package = ReleasePackage();
      final source = ReleaseSource([package]);
      final release = BengleFirmwareRelease(client: source.client);
      expect((await check(release)).candidate, isNotNull);

      final result = await release.acquire(candidate: package.candidate);

      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
      expect(result.detail, contains('bengle_observed_candidate'));
      expect(source.archiveRequests, isEmpty);
    });

    test(
      'acquires a newly published release and refuses the superseded one',
      () async {
        final first = ReleasePackage();
        final source = ReleaseSource([first]);
        final release = BengleFirmwareRelease(client: source.client);
        final superseded = (await check(release)).candidate!;

        final next = ReleasePackage(releaseVersion: '2.0.0', releaseId: 7004);
        source.publish(next);
        final selected = (await check(release)).candidate!;
        expect(selected.releaseTag, next.tag);

        final acquired = await release.acquire(candidate: selected);
        expect(acquired.status, FirmwarePackageStatus.verified);
        expect(acquired.package!.releaseTag, next.tag);
        expect(acquired.package!.copyImageBytes(), next.imageBytes);

        final stale = await release.acquire(candidate: superseded);
        expect(stale.status, FirmwarePackageStatus.rejected);
        expect(
          stale.rejection,
          FirmwarePackageRejection.pinnedCandidateMismatch,
        );
        expect(stale.detail, contains('bengle_observed_candidate'));
        expect(source.archiveRequests, hasLength(1));
      },
    );

    test(
      'refuses a candidate of a stream this instance did not check',
      () async {
        final stable = ReleasePackage(channel: FirmwareReleaseChannel.stable);
        final source = ReleaseSource([stable]);
        final release = BengleFirmwareRelease(client: source.client);
        expect(
          (await check(release)).status,
          FirmwareReleaseCheckStatus.nonePublished,
        );

        final result = await release.acquire(candidate: stable.candidate);

        expect(
          result.rejection,
          FirmwarePackageRejection.pinnedCandidateMismatch,
        );
        expect(result.detail, contains('bengle_observed_candidate'));
        expect(source.archiveRequests, isEmpty);
      },
    );

    test('acquires the checked candidate of each stream', () async {
      final stable = ReleasePackage(channel: FirmwareReleaseChannel.stable);
      final nightly = ReleasePackage(releaseId: 7004);
      final source = ReleaseSource([stable, nightly]);
      final release = BengleFirmwareRelease(client: source.client);

      final stableCandidate = (await check(
        release,
        channel: FirmwareReleaseChannel.stable,
      )).candidate!;
      final nightlyCandidate = (await check(release)).candidate!;

      final stableResult = await release.acquire(candidate: stableCandidate);
      final nightlyResult = await release.acquire(candidate: nightlyCandidate);

      expect(stableResult.package!.releaseTag, stable.tag);
      expect(stableResult.package!.channel, FirmwareReleaseChannel.stable);
      expect(nightlyResult.package!.releaseTag, nightly.tag);
      expect(nightlyResult.package!.channel, FirmwareReleaseChannel.nightly);
      expect(source.archiveRequests, hasLength(2));
    });

    test('refuses a candidate from another family without fetching', () async {
      final de1 = SyntheticPackage();
      final source = ReleaseSource([ReleasePackage()]);
      final release = BengleFirmwareRelease(client: source.client);

      final result = await release.acquire(candidate: de1.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
      expect(result.package, isNull);
      expect(source.archiveRequests, isEmpty);
    });

    test('rejects an image whose header integrity fails', () async {
      final package = ReleasePackage(image: ReleaseImage(checkSum: 0x00000002));
      final source = ReleaseSource([package]);
      final release = BengleFirmwareRelease(client: source.client);

      final result = await release.acquire(
        candidate: (await check(release)).candidate!,
      );

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
      expect(result.package, isNull);
      expect(source.archiveRequests, hasLength(1));
    });

    test('acquires and verifies a compressed producer image', () async {
      final package = ReleasePackage(image: compressedReleaseImage());
      final source = ReleaseSource([package]);
      final release = BengleFirmwareRelease(client: source.client);

      final candidate = (await check(release)).candidate;
      expect(candidate, isNotNull);
      final artifact = candidate!.descriptor.manifest.artifact;
      expect(artifact.compatibilityRestrictions, isNull);
      expect(bengleArtifactRequiresMs24(artifact), isTrue);

      final result = await release.acquire(candidate: candidate);

      expect(result.status, FirmwarePackageStatus.verified);
      expect(result.package!.copyImageBytes(), package.imageBytes);
      expect(result.package!.manifest.artifact.build, 478);
      final header = BengleFirmwareImageHeader.verify(
        result.package!.copyImageBytes(),
      );
      expect(header.isCompressed, isTrue);
      expect(header.cpuByteCount, 8192);
      expect(source.archiveRequests, hasLength(1));
    });

    test(
      'refuses the ms24 declaration on an image without that marker',
      () async {
        final package = ReleasePackage(
          restrictions: const [
            {
              'code': bengleMs24BootloaderRestrictionCode,
              'reason': 'Needs an MS24 bootloader. ',
            },
          ],
        );
        final source = ReleaseSource([package]);
        final release = BengleFirmwareRelease(client: source.client);

        final checked = await check(release);

        expect(checked.status, FirmwareReleaseCheckStatus.failed);
        expect(checked.candidate, isNull);
        expect(checked.detail, contains('bengle_manifest'));
        expect(checked.detail, contains('bengle_ms24_bootloader'));
        expect(source.archiveRequests, isEmpty);

        final result = await release.acquire(candidate: package.candidate);

        expect(result.rejection, FirmwarePackageRejection.manifestRejected);
        expect(result.detail, contains('bengle_manifest_restriction'));
        expect(source.archiveRequests, isEmpty);
      },
    );

    test('refuses an image whose marker is not the declared one', () async {
      final image = compressedReleaseImage(
        bodyByteCount: 4096,
        cpuByteCount: 2048,
        bleByteCount: 1024,
      );
      final package = ReleasePackage(
        image: image,
        headerJson: <String, Object?>{
          ...image.headerJson,
          'expectedHeaderBoardMarker': releaseMarker,
        },
      );
      final source = ReleaseSource([package]);
      final release = BengleFirmwareRelease(client: source.client);
      final candidate = (await check(release)).candidate;
      expect(
        candidate,
        isNotNull,
        reason: 'metadata alone cannot check the image marker',
      );

      final result = await release.acquire(candidate: candidate!);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
      expect(source.archiveRequests, hasLength(1));
    });

    test(
      'rejects a manifest whose declared length is not its body grid',
      () async {
        final package = ReleasePackage(imageByteLength: 4096 + 8192);
        final source = ReleaseSource([package]);
        final release = BengleFirmwareRelease(client: source.client);

        final result = await release.acquire(candidate: package.candidate);

        expect(result.status, FirmwarePackageStatus.rejected);
        expect(result.rejection, FirmwarePackageRejection.manifestRejected);
        expect(result.detail, contains('bengle_manifest_agreement'));
        expect(source.archiveRequests, isEmpty);
      },
    );

    test(
      'rejects an image whose version differs from its manifest build',
      () async {
        final package = ReleasePackage(image: ReleaseImage(version: 1));
        final source = ReleaseSource([package]);
        final release = BengleFirmwareRelease(client: source.client);
        final candidate = (await check(release)).candidate;
        expect(
          candidate,
          isNotNull,
          reason: 'metadata alone cannot check the image version',
        );

        final result = await release.acquire(candidate: candidate!);

        expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
        expect(result.package, isNull);
        expect(source.archiveRequests, hasLength(1));
      },
    );

    test('rejects a manifest whose header disagrees with the image', () async {
      final image = ReleaseImage();
      final package = ReleasePackage(
        image: image,
        headerJson: <String, Object?>{
          ...image.headerJson,
          'expectedBodyByteCount': 3900,
        },
      );
      final source = ReleaseSource([package]);
      final release = BengleFirmwareRelease(client: source.client);

      final result = await release.acquire(
        candidate: (await check(release)).candidate!,
      );

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
    });
  });
}
