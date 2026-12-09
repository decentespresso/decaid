import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/firmware/bengle_pilot_release.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'package_fixtures.dart';

const String pilotRepository = 'decentespresso/decent-firmware';
const String pilotSourceRepository = 'decentespresso/bengle';
const String pilotSourceCommit = '0123456789abcdef0123456789abcdef01234567';
const String pilotImagePath = 'images/main-cpu-image.bin';
const String pilotDescriptorDigest =
    '0000000000000000000000000000000000000000000000000000000000000000';

const int pilotMarker = 0xBE100001;
const int pilotCompressedMarker = 0xBE100001 | 0x000C0000;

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
final class PilotImage {
  PilotImage({
    this.bodyByteCount = 4096,
    this.cpuByteCount = 2048,
    this.bleByteCount = 1024,
    int version = 478,
    int boardMarker = pilotMarker,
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
  late final Uint8List bytes;

  Map<String, Object?> get headerJson => <String, Object?>{
    'expectedHeaderBoardMarker': pilotMarker,
    'expectedBodyByteCount': bodyByteCount,
    'expectedCpuByteCount': cpuByteCount,
    'expectedBleByteCount': bleByteCount,
  };
}

/// One coherent synthetic pilot package: image, root manifest, descriptor and
/// the pinned candidate a supervising caller would hold.
final class PilotPackage {
  PilotPackage({
    PilotImage? image,
    Uint8List? imageBytes,
    Map<String, Object?>? headerJson,
    this.releaseVersion = '1.0.0',
    String? imageFormat,
    int? imageByteLength,
    String? imageSha256,
    Map<String, Object?>? readback,
    bool omitReadback = false,
    List<Map<String, Object?>>? restrictions,
    Map<String, Object?>? sourceOverride,
  }) {
    final built = image ?? PilotImage();
    this.imageBytes = imageBytes ?? built.bytes;
    final artifactHeader = headerJson ?? built.headerJson;
    final artifact = <String, Object?>{
      'id': 'bengle-nightly-main-cpu',
      'machineFamily': 'bengle',
      'channel': 'nightly',
      'supportedModels': const ['Bengle'],
      'build': 478,
      'versionLabel': '478',
      'imageFormat': imageFormat ?? benglePilotImageFormat,
      'imageVariant': 'normal-application',
      'imagePath': pilotImagePath,
      'byteLength': imageByteLength ?? this.imageBytes.length,
      'sha256': imageSha256 ?? sha256Of(this.imageBytes),
      'releaseNotes': 'Synthetic pilot release.',
      'source':
          sourceOverride ??
          <String, Object?>{
            'repository': pilotSourceRepository,
            'commit': pilotSourceCommit,
            if (!omitReadback)
              'readback':
                  readback ??
                  <String, Object?>{'sha7': '0123456', 'dirty': false},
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
      SyntheticEntry(name: pilotImagePath, content: this.imageBytes),
    ]);

    tag = 'bengle-nightly-v$releaseVersion';
    descriptorJson = <String, Object?>{
      'schemaVersion': 1,
      'releaseTag': tag,
      'machineFamily': 'bengle',
      'channel': 'nightly',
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
      imageFormatProfiles: const [BenglePilotImageFormatProfile()],
    );
    descriptorBytes = utf8.encode(jsonEncode(descriptorJson));
    candidate = FirmwareReleaseCandidate(
      repository: pilotRepository,
      releaseId: 7001,
      releaseTag: tag,
      releaseVersion: descriptor.releaseVersion,
      isPrerelease: true,
      descriptorAssetId: 7002,
      descriptorUrl: descriptorUrlFor(tag),
      descriptorByteLength: descriptorBytes.length,
      descriptorSha256: sha256Of(descriptorBytes),
      archiveAssetId: 7003,
      archiveUrl: archiveUrlFor(tag),
      archiveByteLength: descriptor.archive.byteLength,
      archiveSha256: descriptor.archive.sha256,
      descriptor: descriptor,
    );
  }

  final String releaseVersion;
  late final Uint8List imageBytes;
  late final Map<String, Object?> manifestJson;
  late final Uint8List archiveBytes;
  late final String tag;
  late final Map<String, Object?> descriptorJson;
  late final FirmwareReleaseDescriptor descriptor;
  late final List<int> descriptorBytes;
  late final FirmwareReleaseCandidate candidate;

  String get descriptorSha256 => sha256Of(descriptorBytes);

  FirmwareReleaseCandidate candidateWith({
    String? releaseTag,
    String? descriptorSha256,
    int? archiveByteLength,
    String? archiveSha256,
  }) => FirmwareReleaseCandidate(
    repository: candidate.repository,
    releaseId: candidate.releaseId,
    releaseTag: releaseTag ?? candidate.releaseTag,
    releaseVersion: candidate.releaseVersion,
    isPrerelease: candidate.isPrerelease,
    descriptorAssetId: candidate.descriptorAssetId,
    descriptorUrl: candidate.descriptorUrl,
    descriptorByteLength: candidate.descriptorByteLength,
    descriptorSha256: descriptorSha256 ?? candidate.descriptorSha256,
    archiveAssetId: candidate.archiveAssetId,
    archiveUrl: candidate.archiveUrl,
    archiveByteLength: archiveByteLength ?? candidate.archiveByteLength,
    archiveSha256: archiveSha256 ?? candidate.archiveSha256,
    descriptor: candidate.descriptor,
  );
}

String sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

Uri descriptorUrlFor(String tag) => Uri.https(
  'github.com',
  '/$pilotRepository/releases/download/$tag/firmware-$tag.json',
);

Uri archiveUrlFor(String tag) => Uri.https(
  'github.com',
  '/$pilotRepository/releases/download/$tag/firmware-$tag.zip',
);

/// A controlled GitHub release listing and asset server for the pilot stream.
final class PilotSource {
  PilotSource({required this.package});

  final PilotPackage package;
  final requests = <http.BaseRequest>[];
  final archiveRequests = <http.BaseRequest>[];
  bool listingDisabled = false;

  List<Map<String, Object?>> listing() => [
    {
      'id': 7001,
      'tag_name': package.tag,
      'draft': false,
      'prerelease': true,
      'assets': [
        {
          'id': 7002,
          'name': 'firmware-${package.tag}.json',
          'browser_download_url': descriptorUrlFor(package.tag).toString(),
        },
        {
          'id': 7003,
          'name': 'firmware-${package.tag}.zip',
          'browser_download_url': archiveUrlFor(package.tag).toString(),
        },
      ],
    },
  ];

  late final http.Client client = MockClient.streaming((request, _) async {
    requests.add(request);
    if (listingDisabled) {
      throw StateError('the pilot must not read the release listing here');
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
    return http.StreamedResponse(Stream.value(const []), 404);
  });
}

http.Client unusedClient() => MockClient.streaming(
  (request, _) async =>
      throw StateError('the pilot must not request ${request.url}'),
);

BenglePilotRelease pilotRelease({
  required http.Client client,
  required PilotPackage package,
  String? tag,
  String? descriptorSha256,
}) => BenglePilotRelease(
  client: client,
  tag: tag ?? package.tag,
  descriptorSha256: descriptorSha256 ?? package.descriptorSha256,
);

void main() {
  group('BenglePilotImageHeader', () {
    test('accepts a complete, verifiable raw image', () {
      final image = PilotImage();

      final header = BenglePilotImageHeader.verify(image.bytes);

      expect(header.boardMarker, pilotMarker);
      expect(header.bodyByteCount, image.bodyByteCount);
      expect(header.cpuByteCount, image.cpuByteCount);
      expect(header.bleByteCount, image.bleByteCount);
      expect(header.version, 478);
    });

    test('rejects an image whose block checksum does not match', () {
      final image = PilotImage(corruptPayloadOffset: 16);

      expect(
        () => BenglePilotImageHeader.verify(image.bytes),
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
      final image = PilotImage(checkSum: 0x00000001);

      expect(
        () => BenglePilotImageHeader.verify(image.bytes),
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
      final image = PilotImage(headerSum: 0x00000001);

      expect(
        () => BenglePilotImageHeader.verify(image.bytes),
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
      final image = PilotImage(unusedChecksumValue: 0x00000007);

      expect(
        () => BenglePilotImageHeader.verify(image.bytes),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('unused checksum entry 4'),
          ),
        ),
      );
    });

    test('rejects a compressed-payload board marker', () {
      final image = PilotImage(boardMarker: pilotCompressedMarker);

      expect(
        () => BenglePilotImageHeader.verify(image.bytes),
        throwsA(
          isA<FirmwareImageHeaderRejected>().having(
            (error) => error.message,
            'message',
            contains('raw application marker'),
          ),
        ),
      );
    });

    test('rejects bytes outside the declared block grid', () {
      expect(
        () => BenglePilotImageHeader.verify(
          PilotImage(trailingByteCount: 1).bytes,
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
        () => BenglePilotImageHeader.verify(PilotImage(truncateTo: 5000).bytes),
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
      final cases = <String, PilotImage>{
        'zero body': PilotImage(bodyByteCount: 0),
        'body that fits the format but makes the image too large for upload':
            PilotImage(
              bodyByteCount: 1024 * 960,
              cpuByteCount: 32,
              bleByteCount: 32,
            ),
        'unaligned cpu': PilotImage(cpuByteCount: 2049),
        'cpu above the wall': PilotImage(
          bodyByteCount: 1024 * 900,
          cpuByteCount: 1024 * 384 + 32,
          bleByteCount: 32,
        ),
        'zero ble': PilotImage(bleByteCount: 0),
        'unaligned ble': PilotImage(bleByteCount: 1023),
        'segments beyond the body': PilotImage(
          bodyByteCount: 2048,
          cpuByteCount: 1024,
          bleByteCount: 1024 + 32,
        ),
      };
      for (final entry in cases.entries) {
        expect(
          () => BenglePilotImageHeader.verify(entry.value.bytes),
          throwsA(isA<FirmwareImageHeaderRejected>()),
          reason: entry.key,
        );
      }
    });

    test('rejects an image shorter than its header region', () {
      expect(
        () => BenglePilotImageHeader.verify(Uint8List(4095)),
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

  group('BenglePilotImageFormatProfile', () {
    test('accepts the published header and readback vocabulary', () {
      final package = PilotPackage();

      expect(package.descriptor.manifest.artifact.imageFormat, 'bengle');
      expect(
        package.descriptor.manifest.artifact.header.keys.toSet(),
        benglePilotHeaderKeys,
      );
    });

    test('rejects a header block outside the published vocabulary', () {
      final cases = <String, Map<String, Object?>>{
        'extra key': {...PilotImage().headerJson, 'expectedVersion': 478},
        'missing key': {...PilotImage().headerJson}
          ..remove('expectedBleByteCount'),
        'wrong marker': {
          ...PilotImage().headerJson,
          'expectedHeaderBoardMarker': 0xDE100001,
        },
        'non-numeric body': {
          ...PilotImage().headerJson,
          'expectedBodyByteCount': '4096',
        },
        'zero cpu': {...PilotImage().headerJson, 'expectedCpuByteCount': 0},
        'unaligned ble': {
          ...PilotImage().headerJson,
          'expectedBleByteCount': 1000,
        },
        'segments beyond the body': {
          ...PilotImage().headerJson,
          'expectedCpuByteCount': 3072,
          'expectedBleByteCount': 2048,
        },
      };
      for (final entry in cases.entries) {
        expect(
          () => PilotPackage(headerJson: entry.value),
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
        () => PilotPackage(omitReadback: true),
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
          () => PilotPackage(readback: entry.value),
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
        () => PilotPackage(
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
  });

  group('check', () {
    test('answers with the pinned stream candidate', () async {
      final package = PilotPackage();
      final source = PilotSource(package: package);

      final result = await pilotRelease(client: source.client, package: package)
          .check(
            family: FirmwareReleaseFamily.bengle,
            channel: FirmwareReleaseChannel.nightly,
          );

      expect(result.status, FirmwareReleaseCheckStatus.available);
      expect(result.candidate, isNotNull);
      expect(result.candidate!.releaseTag, package.tag);
      expect(result.candidate!.descriptorSha256, package.descriptorSha256);
      expect(source.archiveRequests, isEmpty);
    });

    test('refuses a stream that points at another tag', () async {
      final newer = PilotPackage(releaseVersion: '2.0.0');
      final source = PilotSource(package: newer);

      final result =
          await pilotRelease(
            client: source.client,
            package: newer,
            tag: 'bengle-nightly-v1.0.0',
            descriptorSha256: pilotDescriptorDigest,
          ).check(
            family: FirmwareReleaseFamily.bengle,
            channel: FirmwareReleaseChannel.nightly,
          );

      expect(result.status, FirmwareReleaseCheckStatus.failed);
      expect(result.issue, FirmwareReleaseCheckIssue.selectedReleaseMalformed);
      expect(result.candidate, isNull);
      expect(result.isComplete, isFalse);
      expect(result.detail, startsWith('pilot_pin_tag:'));
      expect(source.archiveRequests, isEmpty);
    });

    test('refuses a descriptor that is not the pinned digest', () async {
      final package = PilotPackage();
      final source = PilotSource(package: package);

      final result =
          await pilotRelease(
            client: source.client,
            package: package,
            descriptorSha256: pilotDescriptorDigest,
          ).check(
            family: FirmwareReleaseFamily.bengle,
            channel: FirmwareReleaseChannel.nightly,
          );

      expect(result.status, FirmwareReleaseCheckStatus.failed);
      expect(result.candidate, isNull);
      expect(result.detail, startsWith('pilot_pin_descriptor:'));
    });

    test(
      'refuses a stream it does not pin without reading the source',
      () async {
        final package = PilotPackage();
        final source = PilotSource(package: package)..listingDisabled = true;
        final release = pilotRelease(client: source.client, package: package);

        final stable = await release.check(
          family: FirmwareReleaseFamily.bengle,
          channel: FirmwareReleaseChannel.stable,
        );
        final de1 = await release.check(
          family: FirmwareReleaseFamily.de1,
          channel: FirmwareReleaseChannel.nightly,
        );

        for (final result in [stable, de1]) {
          expect(result.status, FirmwareReleaseCheckStatus.failed);
          expect(result.candidate, isNull);
          expect(result.detail, startsWith('pilot_stream:'));
        }
        expect(source.requests, isEmpty);
      },
    );
  });

  group('constructor', () {
    test('pins one Bengle nightly tag and one descriptor digest', () {
      final package = PilotPackage();

      final release = pilotRelease(client: unusedClient(), package: package);

      expect(release.pinnedTag.value, package.tag);
      expect(release.pinnedDescriptorSha256, package.descriptorSha256);
      expect(release.pinnedTag.family, FirmwareReleaseFamily.bengle);
      expect(release.pinnedTag.channel, FirmwareReleaseChannel.nightly);
    });

    test('refuses a tag on another stream or family', () {
      for (final tag in const [
        'bengle-stable-v1.0.0',
        'de1-nightly-v1.0.0',
        'nightly-v1.0.0',
      ]) {
        expect(
          () => BenglePilotRelease(
            client: unusedClient(),
            tag: tag,
            descriptorSha256: pilotDescriptorDigest,
          ),
          throwsA(isA<ArgumentError>()),
          reason: tag,
        );
      }
    });

    test('refuses a descriptor digest that is not a SHA-256', () {
      for (final digest in const ['', 'ABCDEF', '${pilotDescriptorDigest}0']) {
        expect(
          () => BenglePilotRelease(
            client: unusedClient(),
            tag: 'bengle-nightly-v1.0.0',
            descriptorSha256: digest,
          ),
          throwsA(isA<ArgumentError>()),
          reason: digest,
        );
      }
    });
  });

  group('acquire', () {
    Future<FirmwareReleaseCandidate?> check(BenglePilotRelease release) async =>
        (await release.check(
          family: FirmwareReleaseFamily.bengle,
          channel: FirmwareReleaseChannel.nightly,
        )).candidate;

    test(
      'rejects a caller-supplied copy of the checked descriptor digest',
      () async {
        final package = PilotPackage();
        final source = PilotSource(package: package);
        final release = pilotRelease(client: source.client, package: package);
        expect(await check(release), isNotNull);

        final result = await release.acquire(candidate: package.candidate);

        expect(
          result.rejection,
          FirmwarePackageRejection.pinnedCandidateMismatch,
        );
        expect(source.archiveRequests, isEmpty);
      },
    );

    test('acquires and verifies the pinned archive', () async {
      final package = PilotPackage();
      final source = PilotSource(package: package);

      final release = pilotRelease(client: source.client, package: package);
      final candidate = await check(release);
      expect(candidate, isNotNull);
      final result = await release.acquire(candidate: candidate!);

      expect(result.status, FirmwarePackageStatus.verified);
      final verified = result.package!;
      expect(verified.copyImageBytes(), package.imageBytes);
      expect(verified.releaseTag, package.tag);
      expect(verified.family, FirmwareReleaseFamily.bengle);
      expect(verified.channel, FirmwareReleaseChannel.nightly);
      expect(verified.imageSha256, sha256Of(package.imageBytes));
      expect(source.archiveRequests, hasLength(1));
    });

    test('refuses a candidate from another tag without fetching', () async {
      final package = PilotPackage();
      final release = BenglePilotRelease(
        client: unusedClient(),
        tag: package.tag,
        descriptorSha256: package.descriptorSha256,
      );

      final result = await release.acquire(
        candidate: package.candidateWith(releaseTag: 'bengle-nightly-v1.0.1'),
      );

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
      expect(result.detail, contains('pilot_pin_tag'));
    });

    test('refuses a candidate whose descriptor is not the pin', () async {
      final package = PilotPackage();
      final release = BenglePilotRelease(
        client: unusedClient(),
        tag: package.tag,
        descriptorSha256: pilotDescriptorDigest,
      );

      final result = await release.acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
      expect(result.detail, contains('pilot_pin_descriptor'));
    });

    test('refuses a candidate from another family without fetching', () async {
      final de1 = SyntheticPackage();
      final package = PilotPackage();
      final release = pilotRelease(client: unusedClient(), package: package);

      final result = await release.acquire(candidate: de1.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
      expect(result.package, isNull);
    });

    test('rejects an image whose header integrity fails', () async {
      final package = PilotPackage(image: PilotImage(checkSum: 0x00000002));
      final source = PilotSource(package: package);

      final release = pilotRelease(client: source.client, package: package);
      final result = await release.acquire(candidate: (await check(release))!);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
      expect(result.package, isNull);
    });

    test('rejects a compressed-payload image', () async {
      final package = PilotPackage(
        image: PilotImage(boardMarker: pilotCompressedMarker),
      );
      final source = PilotSource(package: package);
      final release = pilotRelease(client: source.client, package: package);
      final result = await release.acquire(candidate: (await check(release))!);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
    });

    test(
      'rejects a manifest whose declared length is not its body grid',
      () async {
        final image = PilotImage();
        final package = PilotPackage(
          image: image,
          imageByteLength: 4096 + 8192,
        );
        final source = PilotSource(package: package);

        final result = await pilotRelease(
          client: source.client,
          package: package,
        ).acquire(candidate: package.candidate);

        expect(result.status, FirmwarePackageStatus.rejected);
        expect(result.rejection, FirmwarePackageRejection.manifestRejected);
        expect(result.detail, contains('pilot_manifest_agreement'));
        expect(source.archiveRequests, isEmpty);
      },
    );

    test(
      'rejects a pinned image whose version differs from its manifest build',
      () async {
        final package = PilotPackage(image: PilotImage(version: 1));
        final source = PilotSource(package: package);
        final release = pilotRelease(client: source.client, package: package);
        final candidate = await check(release);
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
      final image = PilotImage();
      final package = PilotPackage(
        image: image,
        headerJson: <String, Object?>{
          ...image.headerJson,
          'expectedBodyByteCount': 3900,
        },
      );
      final source = PilotSource(package: package);
      final release = pilotRelease(client: source.client, package: package);
      final result = await release.acquire(candidate: (await check(release))!);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
    });
  });
}
