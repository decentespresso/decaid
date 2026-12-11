import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

import 'package_fixtures.dart';
import 'release_fixtures.dart';

const String pinnedArchiveUrl =
    'https://github.com/decentespresso/decent-firmware/releases/download/'
    'de1-stable-v1.2.3/firmware-de1-stable-v1.2.3.zip';

String repeatedHex(String digit) => List<String>.filled(64, digit).join();

final RegExp controlCharacter = RegExp(r'[\x00-\x1f\x7f]');

/// A rejection detail is a bounded, printable diagnostic: no control
/// characters, no remote payload and no profile text.
void expectSanitizedDetail(String? detail) {
  expect(detail, isNotNull);
  expect(detail, isNotEmpty);
  expect(detail!.length, lessThanOrEqualTo(200));
  expect(
    controlCharacter.hasMatch(detail),
    isFalse,
    reason: 'rejection detail carries a control character',
  );
}

void expectNoCredentialHeaders(Iterable<http.BaseRequest> requests) {
  expect(requests, isNotEmpty);
  for (final request in requests) {
    expect(
      request.headers.keys.map((key) => key.toLowerCase()),
      everyElement(isNot(isIn(SyntheticArchiveServer.credentialHeaders))),
    );
  }
}

SyntheticEntry imageEntry(Uint8List imageBytes, {bool corrupt = false}) =>
    SyntheticEntry(
      name: syntheticImagePath,
      content: imageBytes,
      payload: corrupt ? const [0xde, 0xad, 0xbe, 0xef] : null,
    );

Map<String, Object?> manifestWithImage(
  Map<String, Object?> manifestJson, {
  int? byteLength,
  String? sha256,
}) {
  final artifacts = manifestJson['artifacts']! as List<Object?>;
  final artifact = Map<String, Object?>.from(artifacts.single! as Map);
  if (byteLength != null) artifact['byteLength'] = byteLength;
  if (sha256 != null) artifact['sha256'] = sha256;
  return <String, Object?>{
    'schemaVersion': manifestJson['schemaVersion'],
    'artifacts': [artifact],
  };
}

/// A package whose entries are the root manifest plus one built image entry, so
/// a negative fixture only has to describe the image header it breaks.
SyntheticPackage packageWithImageEntry(
  SyntheticEntry Function(Uint8List imageBytes) image,
) => SyntheticPackage(
  entries: (imageBytes, manifestJson) => [
    SyntheticEntry(
      name: syntheticManifestEntryName,
      content: utf8.encode(jsonEncode(manifestJson)),
    ),
    image(imageBytes),
  ],
);

void main() {
  group('verified archives', () {
    test('verifies a stored archive', () {
      final package = SyntheticPackage(
        compression: SyntheticCompression.stored,
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.status, FirmwarePackageStatus.verified);
      expect(result.rejection, isNull);
      expect(result.detail, isNull);
      final verified = result.package!;
      expect(verified.imagePath, syntheticImagePath);
      expect(verified.imageByteLength, package.imageBytes.length);
      expect(verified.copyImageBytes(), package.imageBytes);
      expect(verified.imageSha256, syntheticSha256(package.imageBytes));
      expect(verified.releaseTag, 'de1-stable-v1.2.3');
      expect(verified.family, FirmwareReleaseFamily.de1);
      expect(verified.channel, FirmwareReleaseChannel.stable);
      expect(verified.candidate, same(package.candidate));
      expect(
        verified.manifest.isSemanticallyEqualTo(
          package.candidate.descriptor.manifest,
        ),
        isTrue,
      );
    });

    test('verifies a deflated archive', () {
      final package = SyntheticPackage(
        compression: SyntheticCompression.deflate,
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.status, FirmwarePackageStatus.verified);
      expect(result.package!.copyImageBytes(), package.imageBytes);
    });

    test('verifies a deflated bengle package', () {
      final package = SyntheticPackage(family: 'bengle');

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.status, FirmwarePackageStatus.verified);
      expect(result.package!.family, FirmwareReleaseFamily.bengle);
      expect(result.package!.copyImageBytes(), package.imageBytes);
    });

    test('hands out image bytes that do not alias the verified package', () {
      final package = SyntheticPackage();
      final verified = syntheticAcquirer()
          .verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          )
          .package!;

      final first = verified.copyImageBytes();
      first[0] = 0x00;

      expect(verified.copyImageBytes(), package.imageBytes);
    });

    test('a stored payload may hold ZIP record signatures', () {
      final image = syntheticImage('de1');
      image.setRange(64, 68, const [0x50, 0x4b, 0x05, 0x06]);
      image.setRange(128, 132, const [0x50, 0x4b, 0x06, 0x07]);
      final package = SyntheticPackage(
        imageBytes: image,
        compression: SyntheticCompression.stored,
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.status, FirmwarePackageStatus.verified);
      expect(result.rejection, isNull);
      expect(result.package!.copyImageBytes(), image);
    });

    test('verifies the plain form an ordinary ZIP writer produces', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
            compression: SyntheticCompression.stored,
            versionMadeBy: 0x0014,
            localExtra: producerTimestampExtra,
            centralExtra: producerTimestampExtra,
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            versionMadeBy: 0x031e,
            localExtra: producerTimestampExtra,
            centralExtra: producerTimestampExtra,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.status, FirmwarePackageStatus.verified);
      expect(result.rejection, isNull);
      expect(result.package!.copyImageBytes(), package.imageBytes);
    });
  });

  group('archive transfer', () {
    test('downloads only the pinned archive and verifies it', () async {
      final package = SyntheticPackage();
      final server = SyntheticArchiveServer(body: package.archiveBytes);

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.verified);
      expect(result.package!.copyImageBytes(), package.imageBytes);
      expect(server.requests, hasLength(1));
      expect(server.requests.single.url, package.candidate.archiveUrl);
      expect(server.requests.single.url.toString(), pinnedArchiveUrl);
      expect(server.requests.single.method, 'GET');
      expectNoCredentialHeaders(server.requests);
    });

    test('follows an allowed asset redirect', () async {
      final package = SyntheticPackage();
      final archiveServer = SyntheticArchiveServer();
      archiveServer.respond = (request) {
        if (request.url.host == 'github.com') {
          return http.StreamedResponse(
            Stream.value(const []),
            302,
            headers: {
              'location':
                  'https://release-assets.githubusercontent.com/github-'
                  'production-release-asset/${request.url.pathSegments.last}',
            },
          );
        }
        return http.StreamedResponse(
          Stream.value(package.archiveBytes),
          200,
          contentLength: package.archiveBytes.length,
        );
      };

      final result = await syntheticAcquirer(client: archiveServer.client)
          .acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.verified);
      expect(archiveServer.requests, hasLength(2));
      expect(archiveServer.requests.first.url, package.candidate.archiveUrl);
      expectNoCredentialHeaders(archiveServer.requests);
    });

    test('rejects a declared archive length mismatch before parsing', () async {
      final package = SyntheticPackage();
      final short = package.archiveBytes.sublist(
        0,
        package.archiveBytes.length - 8,
      );
      final server = SyntheticArchiveServer(body: short);

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.archiveLengthMismatch);
      expect(result.package, isNull);
    });

    test('rejects a digest mismatch before parsing the archive', () async {
      final package = SyntheticPackage();
      final replaced = Uint8List.fromList(
        List<int>.filled(package.archiveBytes.length, 0x41),
      );
      final server = SyntheticArchiveServer(body: replaced);

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.archiveDigestMismatch);
      expect(result.package, isNull);
    });

    test(
      'rejects a candidate above the configured archive cap untransferred',
      () async {
        final package = SyntheticPackage();
        final server = SyntheticArchiveServer(body: package.archiveBytes);

        final result = await syntheticAcquirer(
          client: server.client,
          limits: const FirmwarePackageLimits(maxArchiveBytes: 64),
        ).acquire(candidate: package.candidate);

        expect(result.status, FirmwarePackageStatus.rejected);
        expect(result.rejection, FirmwarePackageRejection.archiveTooLarge);
        expect(server.requests, isEmpty);
      },
    );

    test('rejects a body above the declared archive length', () async {
      final package = SyntheticPackage();
      final padded = Uint8List.fromList([...package.archiveBytes, 0]);

      final result = await syntheticAcquirer(
        client: SyntheticArchiveServer(body: padded).client,
      ).acquire(candidate: package.candidate);

      expect(result.rejection, FirmwarePackageRejection.archiveLengthMismatch);
    });

    test('rejects archive bytes that changed after pinning', () async {
      final pinned = SyntheticPackage();
      final tampered = Uint8List.fromList(pinned.archiveBytes);
      tampered[100] ^= 0xff;
      final server = SyntheticArchiveServer(body: tampered);

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: pinned.candidate);

      expect(result.rejection, FirmwarePackageRejection.archiveDigestMismatch);
      expect(result.package, isNull);
      expect(server.requests.single.url, pinned.candidate.archiveUrl);
    });

    test('rejects the archive of another release', () async {
      final pinned = SyntheticPackage(releaseVersion: '1.2.3');
      final newer = SyntheticPackage(
        releaseVersion: '1.2.4',
        imageBytes: syntheticImage('de1', byteLength: 640),
      );
      final server = SyntheticArchiveServer(body: newer.archiveBytes);

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: pinned.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(
        result.rejection,
        anyOf(
          FirmwarePackageRejection.archiveLengthMismatch,
          FirmwarePackageRejection.archiveDigestMismatch,
        ),
      );
      expect(result.package, isNull);
      expect(server.requests.single.url, pinned.candidate.archiveUrl);
    });

    test('rejects a stalled transfer at the time bound', () async {
      final package = SyntheticPackage();
      final server = SyntheticArchiveServer();
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      server.respond = (_) => http.StreamedResponse(
        body.stream,
        200,
        contentLength: package.archiveBytes.length,
      );
      final stopwatch = Stopwatch()..start();

      final result = await syntheticAcquirer(
        client: server.client,
        limits: const FirmwarePackageLimits(
          requestTimeout: Duration(milliseconds: 100),
        ),
      ).acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.archiveTimedOut);
      expect(result.package, isNull);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('rejects a transport failure', () async {
      final package = SyntheticPackage();
      final server = SyntheticArchiveServer();
      server.respond = (request) => throw http.ClientException(
        'refusing to request ${request.url}',
        request.url,
      );

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.archiveUnavailable);
      expect(result.package, isNull);
    });

    test('rejects an unsuccessful response status', () async {
      final package = SyntheticPackage();
      final server = SyntheticArchiveServer();
      server.respond = (_) =>
          http.StreamedResponse(Stream.value(const []), 404);

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.archiveUnavailable);
      expect(result.detail, contains('404'));
    });

    test('returns no verified package when the caller cancels', () async {
      final package = SyntheticPackage();
      final server = SyntheticArchiveServer();
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      server.respond = (_) => http.StreamedResponse(
        body.stream,
        200,
        contentLength: package.archiveBytes.length,
      );
      final cancellation = Completer<void>();

      final pending =
          syntheticAcquirer(
            client: server.client,
            limits: const FirmwarePackageLimits(
              requestTimeout: Duration(seconds: 30),
            ),
          ).acquire(
            candidate: package.candidate,
            cancellation: cancellation.future,
          );

      await waitForRequest(server);
      cancellation.complete();
      final result = await pending.timeout(const Duration(seconds: 5));

      expect(result.status, FirmwarePackageStatus.cancelled);
      expect(result.rejection, isNull);
      expect(result.package, isNull);
    });

    test('returns no verified package when already cancelled', () async {
      final package = SyntheticPackage();
      final server = SyntheticArchiveServer(body: package.archiveBytes);
      final cancellation = Completer<void>()..complete();

      final result = await syntheticAcquirer(client: server.client).acquire(
        candidate: package.candidate,
        cancellation: cancellation.future,
      );

      expect(result.status, FirmwarePackageStatus.cancelled);
      expect(result.package, isNull);
    });

    test(
      'returns no verified package when stalled headers are cancelled',
      () async {
        final package = SyntheticPackage();
        final requests = <http.BaseRequest>[];
        final client = MockClient.streaming((request, _) {
          requests.add(request);
          return Completer<http.StreamedResponse>().future;
        });
        final cancellation = Completer<void>();
        final stopwatch = Stopwatch()..start();

        final pending =
            syntheticAcquirer(
              client: client,
              limits: const FirmwarePackageLimits(
                requestTimeout: Duration(seconds: 20),
              ),
            ).acquire(
              candidate: package.candidate,
              cancellation: cancellation.future,
            );
        for (var attempt = 0; attempt < 200 && requests.isEmpty; attempt++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(requests, hasLength(1));

        cancellation.complete();
        final result = await pending.timeout(const Duration(seconds: 2));

        expect(result.status, FirmwarePackageStatus.cancelled);
        expect(result.rejection, isNull);
        expect(result.package, isNull);
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );
  });

  group('pinned candidate', () {
    test('rejects a candidate whose length disagrees with its descriptor', () {
      final package = SyntheticPackage();

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidateWith(
          archiveByteLength: package.archiveBytes.length + 1,
        ),
        archiveBytes: package.archiveBytes,
      );

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
    });

    test('rejects a candidate whose digest disagrees with its descriptor', () {
      final package = SyntheticPackage();

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidateWith(archiveSha256: repeatedHex('f')),
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
    });

    test('rejects an archive URL that is not the pinned download URL', () {
      final package = SyntheticPackage();

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidateWith(
          archiveUrl: Uri.parse(
            'https://github.com/decentespresso/decent-firmware/releases/'
            'download/de1-stable-v1.2.4/firmware-de1-stable-v1.2.4.zip',
          ),
        ),
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
    });

    test('rejects a release tag the descriptor does not describe', () {
      final package = SyntheticPackage();

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidateWith(releaseTag: 'de1-stable-v1.2.4'),
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.pinnedCandidateMismatch,
      );
    });

    test('rejects a candidate above the configured archive cap', () {
      final package = SyntheticPackage();

      final result =
          syntheticAcquirer(
            limits: const FirmwarePackageLimits(maxArchiveBytes: 128),
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.archiveTooLarge);
    });
  });

  group('archive structure', () {
    test('rejects bytes that are not a ZIP archive', () {
      final garbage = Uint8List.fromList(List<int>.filled(512, 0x41));
      final package = SyntheticPackage(
        archiveByteLengthClaim: garbage.length,
        archiveSha256Claim: syntheticSha256(garbage),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: garbage,
      );

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
    });

    test('rejects a truncated archive', () {
      final package = SyntheticPackage();
      final truncated = package.archiveBytes.sublist(
        0,
        package.archiveBytes.length - 12,
      );
      final claimed = SyntheticPackage(
        archiveByteLengthClaim: truncated.length,
        archiveSha256Claim: syntheticSha256(truncated),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: claimed.candidate,
        archiveBytes: truncated,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
    });

    test('rejects trailing bytes after the archive end record', () {
      final package = SyntheticPackage(trailingBytes: true);

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
    });

    test('rejects an archive with two end-of-central-directory records', () {
      final package = SyntheticPackage(duplicateEndOfCentralDirectory: true);

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
    });

    test('rejects an archive whose end record counts other entries', () {
      final package = SyntheticPackage(entryCountOverride: 3);

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
    });

    test('rejects a zip64 entry', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            zip64: true,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
    });

    test('rejects a central directory entry comment', () {
      final package = packageWithImageEntry(
        (imageBytes) => SyntheticEntry(
          name: syntheticImagePath,
          content: imageBytes,
          comment: 'produced by a tool that signs its entries',
        ),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
      expect(result.package, isNull);
    });

    test('rejects a ZIP64 extra field in a local header', () {
      final package = packageWithImageEntry(
        (imageBytes) => SyntheticEntry(
          name: syntheticImagePath,
          content: imageBytes,
          localExtra: zip64ExtraField(uncompressedSize: imageBytes.length),
        ),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
      expect(result.package, isNull);
    });

    test('rejects a malformed central directory extra field', () {
      final package = packageWithImageEntry(
        (imageBytes) => SyntheticEntry(
          name: syntheticImagePath,
          content: imageBytes,
          centralExtra: malformedExtra,
        ),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
      expect(result.package, isNull);
    });

    test('rejects a malformed local header extra field', () {
      final package = packageWithImageEntry(
        (imageBytes) => SyntheticEntry(
          name: syntheticImagePath,
          content: imageBytes,
          localExtra: malformedExtra,
        ),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
      expect(result.package, isNull);
    });

    test('rejects ZIP64 end-of-central-directory framing', () {
      final package = SyntheticPackage(zip64EndOfCentralDirectory: true);

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
      expect(result.detail, contains('ZIP64'));
    });

    test(
      'treats a ZIP64 locator shaped extra field as metadata, not framing',
      () {
        final package = packageWithImageEntry(
          (imageBytes) => SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            centralExtra: const [
              0x55,
              0x54,
              0x14,
              0x00,
              ...zip64EndOfCentralDirectoryLocator,
            ],
          ),
        );
        final bytes = package.archiveBytes;
        expect(
          bytes.sublist(bytes.length - 42, bytes.length - 22),
          zip64EndOfCentralDirectoryLocator,
        );

        final result = syntheticAcquirer().verifyArchive(
          candidate: package.candidate,
          archiveBytes: bytes,
        );

        expect(result.status, FirmwarePackageStatus.verified);
        expect(result.package!.copyImageBytes(), package.imageBytes);
      },
    );

    test('rejects a duplicate entry name', () {
      final package = SyntheticPackage(
        extraEntries: const [
          SyntheticEntry(name: syntheticManifestEntryName, content: []),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.duplicateEntryName);
    });

    test('rejects more entries than the configured cap', () {
      final package = SyntheticPackage(
        extraEntries: [
          for (var index = 0; index < 20; index++)
            SyntheticEntry(name: 'notes/$index.txt', content: const [1]),
        ],
      );

      final result =
          syntheticAcquirer(limits: const FirmwarePackageLimits(maxEntries: 4))
              .verifyArchive(
                candidate: package.candidate,
                archiveBytes: package.archiveBytes,
              );

      expect(result.rejection, FirmwarePackageRejection.tooManyEntries);
    });

    test('rejects an extra archive entry', () {
      final package = SyntheticPackage(
        extraEntries: const [
          SyntheticEntry(name: 'images/extra.bin', content: [1, 2, 3]),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.unexpectedArchiveInventory,
      );
    });

    test('rejects an unexpected entry before expanding the root manifest', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          const SyntheticEntry(
            name: syntheticManifestEntryName,
            content: [0x7b],
          ),
          SyntheticEntry(name: syntheticImagePath, content: imageBytes),
          const SyntheticEntry(name: 'images/extra.bin', content: [1, 2, 3]),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.unexpectedArchiveInventory,
      );
    });

    test('rejects entry spans that overlap each other', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
            compression: SyntheticCompression.stored,
            spanPadding: 30 + syntheticImagePath.length + 8,
          ),
          SyntheticEntry(name: syntheticImagePath, content: imageBytes),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
      expect(result.package, isNull);
    });

    test('rejects bytes before the first local header', () {
      final package = SyntheticPackage(prefixLength: 16);

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
      expect(result.package, isNull);
    });

    test('rejects an entry the manifest does not name', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(name: 'images/other.bin', content: imageBytes),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.unexpectedArchiveInventory,
      );
    });

    test('rejects an archive without a root manifest', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: 'nested/$syntheticManifestEntryName',
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(name: syntheticImagePath, content: imageBytes),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.unexpectedArchiveInventory,
      );
    });

    test('rejects a directory entry', () {
      final package = SyntheticPackage(
        extraEntries: const [SyntheticEntry(name: 'images/', content: [])],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.unsupportedEntryKind);
    });

    test('rejects an entry name that escapes the archive root', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(name: '../$syntheticImagePath', content: imageBytes),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.invalidEntryName);
    });

    test('rejects an absolute entry name', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(name: '/$syntheticImagePath', content: imageBytes),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.invalidEntryName);
    });

    test('rejects an entry name with a backslash', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: r'images\provisional-image.bin',
            content: imageBytes,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.invalidEntryName);
    });

    test('rejects an entry name with an ambiguous segment', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: 'images/./provisional-image.bin',
            content: imageBytes,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.invalidEntryName);
    });

    test('rejects a symbolic link entry', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: utf8.encode('/etc/passwd'),
            versionMadeBy: 0x0314,
            unixMode: 0xa1ff,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.unsupportedEntryKind);
    });

    test('rejects an encrypted entry', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            flags: 0x0001,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.encryptedEntry);
    });

    test('rejects an entry flagged with a data descriptor', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            flags: 0x0008,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.unsupportedEntryFlags);
    });

    test('rejects an unsupported compression method', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            compression: SyntheticCompression.bzip2,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(
        result.rejection,
        FirmwarePackageRejection.unsupportedEntryCompression,
      );
    });

    test(
      'rejects an entry whose local header disagrees with the directory',
      () {
        final package = SyntheticPackage(
          entries: (imageBytes, manifestJson) => [
            SyntheticEntry(
              name: syntheticManifestEntryName,
              content: utf8.encode(jsonEncode(manifestJson)),
            ),
            SyntheticEntry(
              name: syntheticImagePath,
              content: imageBytes,
              localDeclaredUncompressedSize: imageBytes.length + 1,
            ),
          ],
        );

        final result = syntheticAcquirer().verifyArchive(
          candidate: package.candidate,
          archiveBytes: package.archiveBytes,
        );

        expect(
          result.rejection,
          FirmwarePackageRejection.entryMetadataMismatch,
        );
      },
    );

    test('rejects an entry whose local header signature is wrong', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            localSignature: 0x04034b51,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.entryMetadataMismatch);
    });

    test('rejects a local header that overruns the archive', () {
      final base = SyntheticPackage();
      final overrun = Uint8List.fromList(base.archiveBytes);
      overrun[26] = 0xff;
      overrun[27] = 0xff;
      final package = SyntheticPackage(
        archiveByteLengthClaim: overrun.length,
        archiveSha256Claim: syntheticSha256(overrun),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: overrun,
      );

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.entryMetadataMismatch);
    });

    test('rejects an entry that declares fewer bytes than it emits', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            declaredUncompressedSize: 4,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.entryMetadataMismatch);
    });

    test('rejects an entry whose CRC does not match its content', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          SyntheticEntry(
            name: syntheticImagePath,
            content: imageBytes,
            crc32: 0,
          ),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.crcMismatch);
    });

    test('rejects an unreadable deflated entry', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          imageEntry(imageBytes, corrupt: true),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.archiveNotSupported);
    });
  });

  group('bounded output', () {
    test('rejects an image above the per-entry byte cap', () {
      final package = SyntheticPackage(
        imageBytes: syntheticImage('de1', byteLength: 4096),
      );

      final result =
          syntheticAcquirer(
            limits: const FirmwarePackageLimits(maxImageBytes: 1024),
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.entryTooLarge);
    });

    test('rejects cumulative output above the total cap', () {
      final package = SyntheticPackage(
        imageBytes: syntheticImage('de1', byteLength: 4096),
      );

      final result =
          syntheticAcquirer(
            limits: const FirmwarePackageLimits(
              maxTotalUncompressedBytes: 4096,
            ),
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(
        result.rejection,
        FirmwarePackageRejection.totalUncompressedTooLarge,
      );
    });

    test('rejects a manifest above the manifest byte cap', () {
      final package = SyntheticPackage();

      final result =
          syntheticAcquirer(
            limits: const FirmwarePackageLimits(maxManifestBytes: 128),
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.manifestTooLarge);
    });

    test('rejects a manifest nested deeper than the depth cap', () {
      final package = SyntheticPackage();

      final result =
          syntheticAcquirer(
            limits: const FirmwarePackageLimits(maxManifestDepth: 2),
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.manifestTooDeep);
    });

    test('rejects a stored image above the per-entry byte cap', () {
      final package = SyntheticPackage(
        imageBytes: syntheticImage('de1', byteLength: 4096),
        compression: SyntheticCompression.stored,
      );

      final result =
          syntheticAcquirer(
            limits: const FirmwarePackageLimits(maxImageBytes: 1024),
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.entryTooLarge);
    });

    test('stops deflate output at the cap before a malformed tail', () {
      const emitted = 128 * 1024;
      final package = packageWithImageEntry(
        (imageBytes) => SyntheticEntry(
          name: syntheticImagePath,
          content: imageBytes,
          declaredUncompressedSize: emitted,
          payload: deflatedWithMalformedTail(emitted),
        ),
      );

      final result =
          syntheticAcquirer(
            limits: const FirmwarePackageLimits(maxImageBytes: 1024),
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.entryTooLarge);
      expect(result.detail, contains('1024'));
      expect(result.package, isNull);
    });
  });

  group('failure diagnostics', () {
    test('keeps a rejected transfer message out of the result', () async {
      final package = SyntheticPackage();
      final server = SyntheticArchiveServer();
      server.respond = (request) => throw http.ClientException(
        'Refusing to request https://user:password@example.invalid/fw.zip'
        '?signature=secret-token\n',
        request.url,
      );

      final result = await syntheticAcquirer(client: server.client)
          .acquire(candidate: package.candidate);

      expect(result.status, FirmwarePackageStatus.rejected);
      expect(result.rejection, FirmwarePackageRejection.archiveUnavailable);
      expectSanitizedDetail(result.detail);
      expect(result.detail, isNot(contains('password')));
      expect(result.detail, isNot(contains('signature')));
      expect(result.detail, isNot(contains('https://')));
    });

    test('keeps an unsupported manifest field name out of the result', () {
      final valid =
          SyntheticPackage().descriptorJson['manifest']!
              as Map<String, Object?>;
      final hostile = <String, Object?>{
        ...valid,
        'secret-key\n': 'https://user:password@example.invalid/?signature=tok',
      };
      final package = SyntheticPackage(
        archiveManifestJson: hostile,
        descriptorManifestJson: valid,
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.manifestRejected);
      expectSanitizedDetail(result.detail);
      expect(result.detail, contains('unknown_field'));
      expect(result.detail, isNot(contains('secret-key')));
      expect(result.detail, isNot(contains('password')));
    });

    test('keeps a header profile message out of the result', () {
      final package = SyntheticPackage();

      final result =
          syntheticAcquirer(
            headerProfiles: const [RejectingDe1ImageHeaderProfile()],
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
      expectSanitizedDetail(result.detail);
      expect(result.detail, isNot(contains('secret-token')));
      expect(result.detail, isNot(contains('password')));
    });

    test('keeps an entry name with control characters out of the result', () {
      final package = packageWithImageEntry(
        (imageBytes) => SyntheticEntry(
          name: 'images/\u0001secret-image.bin',
          content: imageBytes,
        ),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.invalidEntryName);
      expectSanitizedDetail(result.detail);
      expect(result.detail, isNot(contains('secret-image')));
    });
  });

  group('manifest agreement', () {
    test('rejects an archive manifest that differs from the descriptor', () {
      final package = SyntheticPackage(
        descriptorManifestJson: manifestWithImage(
          SyntheticPackage().descriptorJson['manifest']!
              as Map<String, Object?>,
          byteLength: 4096,
        ),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.manifestMismatch);
    });

    test('checks manifest agreement before expanding the image', () {
      final package = SyntheticPackage(
        descriptorManifestJson: manifestWithImage(
          SyntheticPackage().descriptorJson['manifest']!
              as Map<String, Object?>,
          byteLength: 4096,
        ),
        entries: (imageBytes, manifestJson) => [
          SyntheticEntry(
            name: syntheticManifestEntryName,
            content: utf8.encode(jsonEncode(manifestJson)),
          ),
          imageEntry(imageBytes, corrupt: true),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.manifestMismatch);
    });

    test('rejects an unsupported archive manifest schema version', () {
      final package = SyntheticPackage(
        archiveManifestJson: <String, Object?>{
          'schemaVersion': 2,
          'artifacts': const <Object?>[],
        },
        descriptorManifestJson:
            SyntheticPackage().descriptorJson['manifest']!
                as Map<String, Object?>,
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.manifestRejected);
      expect(result.detail, contains('unsupported_manifest_schema_version'));
    });

    test('rejects an archive manifest that is not JSON', () {
      final package = SyntheticPackage(
        entries: (imageBytes, manifestJson) => [
          const SyntheticEntry(
            name: syntheticManifestEntryName,
            content: [0x7b, 0x22],
          ),
          SyntheticEntry(name: syntheticImagePath, content: imageBytes),
        ],
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.manifestRejected);
    });
  });

  group('image gates', () {
    test('rejects an image length that disagrees with the manifest', () {
      final package = SyntheticPackage(manifestImageByteLength: 4096);

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.imageLengthMismatch);
    });

    test('rejects an image digest that disagrees with the manifest', () {
      final package = SyntheticPackage(manifestImageSha256: repeatedHex('a'));

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.imageDigestMismatch);
    });

    test('rejects an image the family header profile refuses', () {
      final package = SyntheticPackage(
        imageBytes: Uint8List.fromList(List<int>.filled(512, 0x31)),
      );

      final result = syntheticAcquirer().verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.invalidImageHeader);
      expect(result.detail, isNotEmpty);
    });

    test('a mutating header profile cannot change the verified image', () {
      final package = SyntheticPackage();
      final profile = MutatingDe1ImageHeaderProfile();

      final result = syntheticAcquirer(headerProfiles: [profile]).verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(profile.calls, 1);
      expect(result.status, FirmwarePackageStatus.verified);
      final verified = result.package!;
      expect(verified.copyImageBytes(), package.imageBytes);
      expect(syntheticSha256(verified.copyImageBytes()), verified.imageSha256);
    });

    test('rejects a package with no registered header profile', () {
      final package = SyntheticPackage();

      final result = syntheticAcquirer(headerProfiles: const []).verifyArchive(
        candidate: package.candidate,
        archiveBytes: package.archiveBytes,
      );

      expect(result.rejection, FirmwarePackageRejection.unsupportedImageFormat);
      expect(result.detail, contains(syntheticDe1ImageFormat));
    });

    test('rejects a header profile registered for another family', () {
      final package = SyntheticPackage();

      final result =
          syntheticAcquirer(
            headerProfiles: const [SyntheticBengleImageHeaderProfile()],
          ).verifyArchive(
            candidate: package.candidate,
            archiveBytes: package.archiveBytes,
          );

      expect(result.rejection, FirmwarePackageRejection.unsupportedImageFormat);
    });
  });
}
