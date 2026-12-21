import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/firmware/de1_firmware_header.dart';
import 'package:reaprime/src/services/firmware/de1_release_image_format_profile.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

import 'published_de1_fixture.dart';

const List<FirmwareImageFormatProfile> productionDe1Profiles = [
  De1ReleaseImageFormatProfile(),
];

void main() {
  group('published DE1 metadata', () {
    test('accepts the published 1358 descriptor unchanged', () {
      final descriptor = FirmwareReleaseDescriptor.parse(
        publishedDe1Stable1358DescriptorJson,
        imageFormatProfiles: productionDe1Profiles,
      );

      expect(descriptor.schemaVersion, 1);
      expect(descriptor.releaseTag, publishedDe1Stable1358Tag);
      expect(descriptor.machineFamily, FirmwareReleaseFamily.de1);
      expect(descriptor.channel, FirmwareReleaseChannel.stable);
      expect(descriptor.releaseVersion.toString(), '1358.0.0');
      expect(descriptor.archive.fileName, 'firmware-de1-stable-v1358.0.0.zip');
      expect(descriptor.archive.byteLength, 464606);
      expect(
        descriptor.archive.sha256,
        '98ea20692112ef9eeead1566dbbb63bb4cf5f0ae11418014280d64d096d66d2a',
      );

      final artifact = descriptor.manifest.artifact;
      expect(artifact.id, 'de1-1358');
      expect(artifact.machineFamily, FirmwareReleaseFamily.de1);
      expect(artifact.channel, FirmwareReleaseChannel.stable);
      expect(artifact.build, publishedDe1Stable1358Build);
      expect(artifact.versionLabel, '1358');
      expect(artifact.imageFormat, de1ReleaseImageFormat);
      expect(
        artifact.imageVariant,
        FirmwareReleaseImageVariant.normalApplication,
      );
      expect(artifact.imagePath, 'images/fwupdate-0000000-1358.dat');
      expect(artifact.byteLength, 463872);
      expect(artifact.supportedModels, contains('DE1XXXL'));
      expect(artifact.source.repository, 'tadelv/de1firmware');
      expect(
        artifact.source.commit,
        '555e59df6df540777a0f2d9a0fb2e0af6389e05d',
      );
      expect(artifact.header, {
        'expectedHeaderBoardMarker': De1FirmwareHeader.de1BoardMarker,
        'expectedBodyByteCount': 461824,
        'expectedCpuByteCount': 298880,
      });
      expect(
        artifact.source.readback,
        isNull,
        reason: 'the published release publishes no readback metadata',
      );
      expect(artifact.compatibilityRestrictions, isNull);
    });

    test('verifies the published release and its two assets', () {
      final descriptor = FirmwareReleaseDescriptor.parse(
        publishedDe1Stable1358DescriptorJson,
        imageFormatProfiles: productionDe1Profiles,
      );

      expect(
        () => descriptor.verifySelectedRelease(
          releaseTag: publishedDe1Stable1358Tag,
          isPrerelease: false,
          assetNames: const [
            'firmware-de1-stable-v1358.0.0.json',
            'firmware-de1-stable-v1358.0.0.zip',
          ],
        ),
        returnsNormally,
      );
    });

    test('claims exactly one family and image format', () {
      const profile = De1ReleaseImageFormatProfile();

      expect(profile.family, FirmwareReleaseFamily.de1);
      expect(profile.imageFormat, 'de1');
    });

    test('parses nothing without a registered profile', () {
      expect(
        () => FirmwareReleaseDescriptor.parse(
          publishedDe1Stable1358DescriptorJson,
        ),
        throwsA(
          isA<FirmwareReleaseFormatException>().having(
            (error) => error.reason,
            'reason',
            FirmwareReleaseRejection.unsupportedImageFormat,
          ),
        ),
      );
    });
  });

  group('header expectation', () {
    final rejections = <String, (void Function(Map<String, Object?>), Object)>{
      'a board marker that is not the DE1 marker': (
        (artifact) =>
            _header(artifact)['expectedHeaderBoardMarker'] = 0xDE100002,
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a body byte count of zero': (
        (artifact) => _header(artifact)['expectedBodyByteCount'] = 0,
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a negative body byte count': (
        (artifact) => _header(artifact)['expectedBodyByteCount'] = -1,
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a body byte count above the canonical bound': (
        (artifact) => _header(artifact)['expectedBodyByteCount'] =
            De1FirmwareHeader.maxCanonicalBodyByteLength + 1,
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a cpu byte count of zero': (
        (artifact) => _header(artifact)['expectedCpuByteCount'] = 0,
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a cpu byte count above its body': (
        (artifact) => _header(artifact)['expectedCpuByteCount'] = 461825,
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a missing cpu byte count': (
        (artifact) => _header(artifact).remove('expectedCpuByteCount'),
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a missing board marker': (
        (artifact) => _header(artifact).remove('expectedHeaderBoardMarker'),
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'an extra header field': (
        (artifact) => _header(artifact)['expectedHeaderChecksum'] = 1,
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a mistyped body byte count': (
        (artifact) => _header(artifact)['expectedBodyByteCount'] = '461824',
        FirmwareReleaseRejection.invalidHeaderExpectation,
      ),
      'a header that is not an object': (
        (artifact) => artifact['header'] = 'de1',
        FirmwareReleaseRejection.invalidFieldType,
      ),
    };

    for (final entry in rejections.entries) {
      test('rejects ${entry.key}', () {
        final descriptor = _publishedDescriptor();
        entry.value.$1(_artifact(descriptor));

        expect(
          () => FirmwareReleaseDescriptor.fromJson(
            descriptor,
            imageFormatProfiles: productionDe1Profiles,
          ),
          throwsA(
            isA<FirmwareReleaseFormatException>().having(
              (error) => error.reason,
              'reason',
              entry.value.$2,
            ),
          ),
        );
      });
    }
  });

  group('readback metadata', () {
    final rejections = <String, Map<String, Object?>>{
      'an empty readback block': <String, Object?>{},
      'a commit-prefix readback block': <String, Object?>{
        'commitPrefixLength': 7,
      },
      'a SHA MMR readback block': <String, Object?>{
        'shaMmr': 'sha256:0000000000000000000000000000000000000000000',
      },
    };

    for (final entry in rejections.entries) {
      test('rejects ${entry.key} as unverifiable', () {
        final descriptor = _publishedDescriptor();
        _source(_artifact(descriptor))['readback'] = entry.value;

        expect(
          () => FirmwareReleaseDescriptor.fromJson(
            descriptor,
            imageFormatProfiles: productionDe1Profiles,
          ),
          throwsA(
            isA<FirmwareReleaseFormatException>().having(
              (error) => error.reason,
              'reason',
              FirmwareReleaseRejection.invalidSourceReadback,
            ),
          ),
        );
      });
    }
  });

  group('compatibility', () {
    test('rejects a restriction code this profile has no evidence for', () {
      final descriptor = _publishedDescriptor();
      _artifact(descriptor)['compatibility'] = <String, Object?>{
        'restrictions': [
          <String, Object?>{
            'code': 'requires_bootloader_2',
            'reason': 'Provisional fixture restriction.',
          },
        ],
      };

      expect(
        () => FirmwareReleaseDescriptor.fromJson(
          descriptor,
          imageFormatProfiles: productionDe1Profiles,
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

    test('accepts a compatibility block that states no restriction', () {
      final descriptor = _publishedDescriptor();
      _artifact(descriptor)['compatibility'] = <String, Object?>{
        'restrictions': <Object?>[],
      };

      final parsed = FirmwareReleaseDescriptor.fromJson(
        descriptor,
        imageFormatProfiles: productionDe1Profiles,
      );

      expect(parsed.manifest.artifact.compatibilityRestrictions, isEmpty);
    });
  });

  group('machine family', () {
    test('registers no Bengle image format', () {
      final descriptor = _bengleDescriptor();

      expect(
        () => FirmwareReleaseDescriptor.fromJson(
          descriptor,
          imageFormatProfiles: productionDe1Profiles,
        ),
        throwsA(
          isA<FirmwareReleaseFormatException>().having(
            (error) => error.reason,
            'reason',
            FirmwareReleaseRejection.unsupportedImageFormat,
          ),
        ),
      );
    });
  });
}

Map<String, Object?> _publishedDescriptor() =>
    jsonDecode(publishedDe1Stable1358DescriptorJson) as Map<String, Object?>;

Map<String, Object?> _artifact(Map<String, Object?> descriptor) =>
    ((descriptor['manifest']! as Map<String, Object?>)['artifacts']!
                as List<Object?>)
            .single
        as Map<String, Object?>;

Map<String, Object?> _header(Map<String, Object?> artifact) =>
    artifact['header']! as Map<String, Object?>;

Map<String, Object?> _source(Map<String, Object?> artifact) =>
    artifact['source']! as Map<String, Object?>;

/// The published descriptor relabelled as a Bengle release, so the shared
/// model's own family and model checks pass and only the missing profile can
/// reject it.
Map<String, Object?> _bengleDescriptor() {
  const tag = 'bengle-stable-v1358.0.0';
  final descriptor = _publishedDescriptor();
  descriptor['releaseTag'] = tag;
  descriptor['machineFamily'] = 'bengle';
  final archive = descriptor['archive']! as Map<String, Object?>;
  archive['fileName'] = 'firmware-$tag.zip';
  final artifact = _artifact(descriptor);
  artifact['id'] = 'bengle-1358';
  artifact['machineFamily'] = 'bengle';
  artifact['supportedModels'] = <Object?>['Bengle'];
  artifact['imageFormat'] = 'bengle';
  return descriptor;
}
