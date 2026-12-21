import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

import 'release_fixtures.dart';

void main() {
  group('FirmwareReleaseTag', () {
    test('parses the four stream tags', () {
      const expectations =
          <String, (FirmwareReleaseFamily, FirmwareReleaseChannel, String)>{
            'de1-stable-v1358.0.0': (
              FirmwareReleaseFamily.de1,
              FirmwareReleaseChannel.stable,
              '1358.0.0',
            ),
            'de1-nightly-v1359.0.0-1': (
              FirmwareReleaseFamily.de1,
              FirmwareReleaseChannel.nightly,
              '1359.0.0-1',
            ),
            'bengle-stable-v1247.0.0': (
              FirmwareReleaseFamily.bengle,
              FirmwareReleaseChannel.stable,
              '1247.0.0',
            ),
            'bengle-nightly-v1248.0.0-1': (
              FirmwareReleaseFamily.bengle,
              FirmwareReleaseChannel.nightly,
              '1248.0.0-1',
            ),
          };

      expectations.forEach((raw, expected) {
        final tag = FirmwareReleaseTag.parse(raw);
        expect(tag.value, raw);
        expect(tag.family, expected.$1);
        expect(tag.channel, expected.$2);
        expect(tag.releaseVersion.toString(), expected.$3);
      });
    });

    test('derives the exact asset basenames', () {
      final tag = FirmwareReleaseTag.parse('de1-nightly-v1359.0.0-1');

      expect(tag.archiveFileName, 'firmware-de1-nightly-v1359.0.0-1.zip');
      expect(tag.descriptorFileName, 'firmware-de1-nightly-v1359.0.0-1.json');
    });

    test('accepts prerelease and build identifiers in the version part', () {
      final tag = FirmwareReleaseTag.parse('de1-stable-v1.2.3-rc.1+build.5');

      expect(tag.channel, FirmwareReleaseChannel.stable);
      expect(tag.releaseVersion.preRelease, ['rc', '1']);
      expect(tag.releaseVersion.build, ['build', '5']);
    });

    test('exposes the prerelease expectation per channel', () {
      expect(
        FirmwareReleaseTag.parse('de1-stable-v1.2.3').isPrerelease,
        isFalse,
      );
      expect(
        FirmwareReleaseTag.parse('de1-nightly-v1.2.3-1').isPrerelease,
        isTrue,
      );
    });

    test('rejects tags outside the grammar', () {
      const rejected = [
        '',
        'de1-v1.0.0',
        'DE1-stable-v1.0.0',
        'de9-stable-v1.0.0',
        'de1-beta-v1.0.0',
        'de1-stable-1.0.0',
        'de1_stable-v1.0.0',
        'de1-stable-v',
        ' de1-stable-v1.0.0',
        'xde1-stable-v1.0.0',
      ];

      for (final raw in rejected) {
        expectRejection(
          () => FirmwareReleaseTag.parse(raw),
          FirmwareReleaseRejection.invalidReleaseTag,
        );
      }
    });

    test('rejects tags whose version part is not strict SemVer', () {
      const rejected = [
        'de1-stable-v1.0',
        'de1-stable-v1.0.0.0',
        'de1-stable-v01.0.0',
        'de1-stable-v1.00.0',
        'de1-stable-v1.0.0-01',
        'de1-stable-v1.0.0-',
        'de1-stable-v1.0.0+',
        'de1-stable-vv1.0.0',
        'de1-stable-v1.0.0 ',
      ];

      for (final raw in rejected) {
        expectRejection(
          () => FirmwareReleaseTag.parse(raw),
          FirmwareReleaseRejection.invalidReleaseVersion,
        );
      }
    });
  });

  group('FirmwareReleaseVersion', () {
    test('orders numeric components numerically', () {
      expect(
        FirmwareReleaseVersion.parse('1.10.0')
            .compareTo(FirmwareReleaseVersion.parse('1.9.0')),
        greaterThan(0),
      );
      expect(
        FirmwareReleaseVersion.parse('2.0.0')
            .compareTo(FirmwareReleaseVersion.parse('1.99.99')),
        greaterThan(0),
      );
      expect(
        FirmwareReleaseVersion.parse('0.0.1')
            .compareTo(FirmwareReleaseVersion.parse('0.0.1')),
        0,
      );
    });

    test('orders prerelease identifiers per SemVer precedence', () {
      const ordered = [
        '1.0.0-alpha',
        '1.0.0-alpha.1',
        '1.0.0-alpha.beta',
        '1.0.0-beta',
        '1.0.0-beta.2',
        '1.0.0-beta.11',
        '1.0.0-rc.1',
        '1.0.0',
        '1.1.0',
      ];

      for (var index = 0; index < ordered.length - 1; index++) {
        final lower = FirmwareReleaseVersion.parse(ordered[index]);
        final higher = FirmwareReleaseVersion.parse(ordered[index + 1]);
        expect(lower.compareTo(higher), lessThan(0), reason: ordered[index]);
        expect(higher.compareTo(lower), greaterThan(0), reason: ordered[index]);
      }
    });

    test('orders nightly numeric prerelease identifiers numerically', () {
      final two = FirmwareReleaseVersion.parse('1359.0.0-2');
      final ten = FirmwareReleaseVersion.parse('1359.0.0-10');

      expect(two.compareTo(ten), lessThan(0));
      expect(ten.compareTo(two), greaterThan(0));
    });

    test(
      'treats build metadata as equal precedence with distinct identity',
      () {
        final withBuildA = FirmwareReleaseVersion.parse('1.0.0+build.a');
        final withBuildB = FirmwareReleaseVersion.parse('1.0.0+build.b');
        final withoutBuild = FirmwareReleaseVersion.parse('1.0.0');

        expect(withBuildA.compareTo(withBuildB), 0);
        expect(withBuildB.compareTo(withBuildA), 0);
        expect(withBuildA.compareTo(withoutBuild), 0);
        expect(withBuildB.compareTo(withoutBuild), 0);
        expect(withBuildA, isNot(equals(withBuildB)));
        expect(withBuildA, isNot(equals(withoutBuild)));
      },
    );

    test('round-trips through toString', () {
      for (final raw in [
        '1.2.3',
        '1359.0.0-1',
        '1.0.0-alpha.beta-1.2',
        '1.0.0+build.5',
        '1.0.0-rc.1+build.5',
      ]) {
        expect(FirmwareReleaseVersion.parse(raw).toString(), raw);
      }
    });

    test('rejects non-strict versions', () {
      for (final raw in [
        '',
        '1',
        '1.0',
        '1.0.0.0',
        '01.0.0',
        '1.00.0',
        '1.0.00',
        'v1.0.0',
        '1.0.0-',
        '1.0.0+',
        '1.0.0-alpha..1',
        '1.0.0-be ta',
        '1.0.0-01',
        '1.0.0-alpha_1',
      ]) {
        expectRejection(
          () => FirmwareReleaseVersion.parse(raw),
          FirmwareReleaseRejection.invalidReleaseVersion,
        );
      }
    });

    test('rejects numeric components outside the integer range', () {
      expectRejection(
        () => FirmwareReleaseVersion.parse('99999999999999999999.0.0'),
        FirmwareReleaseRejection.invalidReleaseVersion,
      );
    });
  });

  group('FirmwareReleaseDescriptor', () {
    test('parses a valid DE1 stable descriptor', () {
      final descriptor = parseDescriptor(validDescriptorJson());

      expect(descriptor.schemaVersion, 1);
      expect(descriptor.releaseTag, 'de1-stable-v1.2.3');
      expect(descriptor.machineFamily, FirmwareReleaseFamily.de1);
      expect(descriptor.channel, FirmwareReleaseChannel.stable);
      expect(descriptor.releaseVersion.toString(), '1.2.3');
      expect(descriptor.archive.fileName, 'firmware-de1-stable-v1.2.3.zip');
      expect(descriptor.archive.byteLength, fixtureArchiveByteLength);
      expect(descriptor.archive.sha256, fixtureArchiveSha256);

      final artifact = descriptor.manifest.artifact;
      expect(descriptor.manifest.schemaVersion, 1);
      expect(artifact.id, 'provisional-de1-stable');
      expect(artifact.build, 1358);
      expect(artifact.imageFormat, syntheticDe1ImageFormat);
      expect(
        artifact.imageVariant,
        FirmwareReleaseImageVariant.normalApplication,
      );
      expect(artifact.imagePath, 'images/provisional-image.bin');
      expect(artifact.byteLength, fixtureImageByteLength);
      expect(artifact.sha256, fixtureImageSha256);
      expect(artifact.supportedModels, {'DE1Pro', 'DE1XL'});
      expect(artifact.source.repository, fixtureSourceRepository);
      expect(artifact.source.commit, fixtureSourceCommit);
      expect(artifact.source.readback, provisionalReadbackJson());
      expect(artifact.header, provisionalDe1HeaderJson());
      expect(
        artifact.compatibilityRestrictions?.single.code,
        'provisional_restriction',
      );
    });

    test('parses a valid Bengle nightly descriptor', () {
      final descriptor = parseDescriptor(
        validDescriptorJson(
          family: 'bengle',
          channel: 'nightly',
          releaseVersion: '1.2.4-1',
        ),
      );

      expect(descriptor.machineFamily, FirmwareReleaseFamily.bengle);
      expect(descriptor.channel, FirmwareReleaseChannel.nightly);
      expect(descriptor.releaseVersion.toString(), '1.2.4-1');
      expect(
        descriptor.archive.fileName,
        'firmware-bengle-nightly-v1.2.4-1.zip',
      );
      expect(descriptor.manifest.artifact.supportedModels, {'Bengle'});
      expect(
        descriptor.manifest.artifact.imageFormat,
        syntheticBengleImageFormat,
      );
      expect(
        descriptor.manifest.artifact.header,
        provisionalBengleHeaderJson(),
      );
      expect(
        descriptor.manifest.artifact.source.readback,
        provisionalReadbackJson(),
      );
    });

    test('keeps release version, build and source commit distinct', () {
      final artifact = parseDescriptor(validDescriptorJson()).manifest.artifact;

      expect(artifact.build, 1358);
      expect(artifact.versionLabel, '1358');
      expect(artifact.source.commit, hasLength(40));
      expect(artifact.source.commit, isNot(contains('1.2.3')));
      expect(artifact.build.toString(), isNot('1.2.3'));
    });

    test('rejects an unsupported descriptor schema version', () {
      for (final version in [0, 2]) {
        final json = validDescriptorJson()..['schemaVersion'] = version;
        expectRejection(
          () => parseDescriptor(json),
          FirmwareReleaseRejection.unsupportedDescriptorSchemaVersion,
        );
      }
    });

    test('rejects unknown descriptor fields', () {
      final json = validDescriptorJson()
        ..['archiveSha256'] = fixtureArchiveSha256;

      expectRejection(
        () => parseDescriptor(json),
        FirmwareReleaseRejection.unknownField,
      );
    });

    test('rejects missing required fields', () {
      final withoutArchive = validDescriptorJson()..remove('archive');
      expectRejection(
        () => parseDescriptor(withoutArchive),
        FirmwareReleaseRejection.missingField,
      );

      final withoutChannel = validDescriptorJson()..remove('channel');
      expectRejection(
        () => parseDescriptor(withoutChannel),
        FirmwareReleaseRejection.missingField,
      );

      final withoutDigest = validDescriptorJson();
      archiveOf(withoutDigest).remove('sha256');
      expectRejection(
        () => parseDescriptor(withoutDigest),
        FirmwareReleaseRejection.missingField,
      );
    });

    test('rejects wrong field types', () {
      final stringSchema = validDescriptorJson()..['schemaVersion'] = '1';
      expectRejection(
        () => parseDescriptor(stringSchema),
        FirmwareReleaseRejection.invalidFieldType,
      );

      final stringLength = validDescriptorJson();
      archiveOf(stringLength)['byteLength'] = '$fixtureArchiveByteLength';
      expectRejection(
        () => parseDescriptor(stringLength),
        FirmwareReleaseRejection.invalidFieldType,
      );

      final fractionalLength = validDescriptorJson();
      archiveOf(fractionalLength)['byteLength'] = 475136.5;
      expectRejection(
        () => parseDescriptor(fractionalLength),
        FirmwareReleaseRejection.invalidFieldType,
      );

      final numericTag = validDescriptorJson()..['releaseTag'] = 42;
      expectRejection(
        () => parseDescriptor(numericTag),
        FirmwareReleaseRejection.invalidFieldType,
      );
    });

    test('rejects a release tag outside the grammar', () {
      final json = validDescriptorJson()..['releaseTag'] = 'de1-stable-1.2.3';

      expectRejection(
        () => parseDescriptor(json),
        FirmwareReleaseRejection.invalidReleaseTag,
      );
    });

    test('rejects family, channel and version disagreement with the tag', () {
      final familyMismatch = validDescriptorJson()
        ..['machineFamily'] = 'bengle';
      expectRejection(
        () => parseDescriptor(familyMismatch),
        FirmwareReleaseRejection.machineFamilyTagMismatch,
      );

      final channelMismatch = validDescriptorJson()..['channel'] = 'nightly';
      expectRejection(
        () => parseDescriptor(channelMismatch),
        FirmwareReleaseRejection.channelTagMismatch,
      );

      final versionMismatch = validDescriptorJson()
        ..['releaseVersion'] = '1.2.4';
      expectRejection(
        () => parseDescriptor(versionMismatch),
        FirmwareReleaseRejection.releaseVersionTagMismatch,
      );
    });

    test('rejects unknown family and channel values', () {
      final unknownFamily = validDescriptorJson()..['machineFamily'] = 'de9';
      expectRejection(
        () => parseDescriptor(unknownFamily),
        FirmwareReleaseRejection.unknownMachineFamily,
      );

      final unknownChannel = validDescriptorJson()..['channel'] = 'beta';
      expectRejection(
        () => parseDescriptor(unknownChannel),
        FirmwareReleaseRejection.unknownChannel,
      );
    });

    test('rejects an archive file name that does not match the tag', () {
      final json = validDescriptorJson();
      archiveOf(json)['fileName'] = 'firmware-de1-nightly-v1.2.3.zip';

      expectRejection(
        () => parseDescriptor(json),
        FirmwareReleaseRejection.archiveFileNameMismatch,
      );
    });

    test('rejects invalid archive byte length and digest', () {
      for (final length in [0, -1]) {
        final json = validDescriptorJson();
        archiveOf(json)['byteLength'] = length;
        expectRejection(
          () => parseDescriptor(json),
          FirmwareReleaseRejection.invalidArchiveByteLength,
        );
      }

      for (final digest in [
        fixtureArchiveSha256.toUpperCase(),
        'abc',
        List.filled(63, 'a').join(),
      ]) {
        final json = validDescriptorJson();
        archiveOf(json)['sha256'] = digest;
        expectRejection(
          () => parseDescriptor(json),
          FirmwareReleaseRejection.invalidArchiveSha256,
        );
      }
    });

    test('verifies the exact asset set', () {
      final descriptor = parseDescriptor(validDescriptorJson());
      final tag = descriptor.releaseTag;

      expect(
        () => descriptor.verifyAssetNames([
          'firmware-$tag.zip',
          'firmware-$tag.json',
        ]),
        returnsNormally,
      );
      expectRejection(
        () => descriptor.verifyAssetNames(['firmware-$tag.zip']),
        FirmwareReleaseRejection.missingAssetName,
      );
      expectRejection(
        () => descriptor.verifyAssetNames([
          'firmware-$tag.zip',
          'firmware-$tag.json',
          'firmware-$tag.sha256',
        ]),
        FirmwareReleaseRejection.unexpectedAssetName,
      );
      expectRejection(
        () => descriptor.verifyAssetNames([
          'firmware-$tag.zip',
          'firmware-$tag.zip',
          'firmware-$tag.json',
        ]),
        FirmwareReleaseRejection.duplicateAssetName,
      );
      expectRejection(
        () => descriptor.verifyAssetNames([
          'Firmware-$tag.zip',
          'firmware-$tag.json',
        ]),
        FirmwareReleaseRejection.unexpectedAssetName,
      );
    });

    test('rejects a descriptor that is not the selected release', () {
      const selectedTag = 'de1-stable-v1.2.3';
      const selectedAssets = [
        'firmware-de1-stable-v1.2.3.zip',
        'firmware-de1-stable-v1.2.3.json',
      ];

      final selected = parseDescriptor(validDescriptorJson());
      expect(
        () => selected.verifySelectedRelease(
          releaseTag: selectedTag,
          isPrerelease: false,
          assetNames: selectedAssets,
        ),
        returnsNormally,
      );

      final otherRelease = parseDescriptor(
        validDescriptorJson(releaseVersion: '1.2.4'),
      );
      expect(otherRelease.releaseTag, 'de1-stable-v1.2.4');
      expectRejection(
        () => otherRelease.verifySelectedRelease(
          releaseTag: selectedTag,
          isPrerelease: false,
          assetNames: selectedAssets,
        ),
        FirmwareReleaseRejection.selectedReleaseMismatch,
      );

      final otherStream = parseDescriptor(
        validDescriptorJson(channel: 'nightly', releaseVersion: '1.2.3-1'),
      );
      expectRejection(
        () => otherStream.verifySelectedRelease(
          releaseTag: 'de1-stable-v1.2.3-1',
          isPrerelease: false,
          assetNames: const [
            'firmware-de1-stable-v1.2.3-1.zip',
            'firmware-de1-stable-v1.2.3-1.json',
          ],
        ),
        FirmwareReleaseRejection.selectedReleaseMismatch,
      );
    });

    test('verifies the prerelease flag of the selected release', () {
      final descriptor = parseDescriptor(validDescriptorJson());
      final nightly = parseDescriptor(
        validDescriptorJson(
          family: 'bengle',
          channel: 'nightly',
          releaseVersion: '1.2.4-1',
        ),
      );

      expect(
        () => nightly.verifySelectedRelease(
          releaseTag: 'bengle-nightly-v1.2.4-1',
          isPrerelease: true,
          assetNames: const [
            'firmware-bengle-nightly-v1.2.4-1.zip',
            'firmware-bengle-nightly-v1.2.4-1.json',
          ],
        ),
        returnsNormally,
      );
      expectRejection(
        () => descriptor.verifySelectedRelease(
          releaseTag: 'de1-stable-v1.2.3',
          isPrerelease: true,
          assetNames: const [
            'firmware-de1-stable-v1.2.3.zip',
            'firmware-de1-stable-v1.2.3.json',
          ],
        ),
        FirmwareReleaseRejection.prereleaseFlagMismatch,
      );
      expectRejection(
        () => nightly.verifySelectedRelease(
          releaseTag: 'bengle-nightly-v1.2.4-1',
          isPrerelease: false,
          assetNames: const [
            'firmware-bengle-nightly-v1.2.4-1.zip',
            'firmware-bengle-nightly-v1.2.4-1.json',
          ],
        ),
        FirmwareReleaseRejection.prereleaseFlagMismatch,
      );
    });

    test('verifies selected release asset names against the selection', () {
      final descriptor = parseDescriptor(validDescriptorJson());

      for (final assets in <List<String>>[
        const ['firmware-de1-stable-v1.2.3.zip'],
        const [
          'firmware-de1-stable-v1.2.3.zip',
          'firmware-de1-stable-v1.2.3.zip',
          'firmware-de1-stable-v1.2.3.json',
        ],
        const [
          'firmware-de1-stable-v1.2.3.zip',
          'firmware-de1-stable-v1.2.3.sha256',
        ],
      ]) {
        expectRejection(
          () => descriptor.verifySelectedRelease(
            releaseTag: 'de1-stable-v1.2.3',
            isPrerelease: false,
            assetNames: assets,
          ),
          isIn([
            FirmwareReleaseRejection.missingAssetName,
            FirmwareReleaseRejection.duplicateAssetName,
            FirmwareReleaseRejection.unexpectedAssetName,
          ]),
        );
      }

      expectRejection(
        () => descriptor.verifySelectedRelease(
          releaseTag: 'de1-stable-1.2.3',
          isPrerelease: false,
          assetNames: const [
            'firmware-de1-stable-v1.2.3.zip',
            'firmware-de1-stable-v1.2.3.json',
          ],
        ),
        FirmwareReleaseRejection.invalidReleaseTag,
      );
    });

    test('rejects a manifest from another family or channel', () {
      final wrongFamily = validDescriptorJson(
        family: 'bengle',
        channel: 'stable',
      );
      (manifestOf(wrongFamily)['artifacts'] as List<Object?>)[0] =
          validArtifactJson(family: 'de1', channel: 'stable');
      expectRejection(
        () => parseDescriptor(wrongFamily),
        FirmwareReleaseRejection.artifactFamilyMismatch,
      );

      final wrongChannel = validDescriptorJson();
      artifactOf(manifestOf(wrongChannel))['channel'] = 'nightly';
      expectRejection(
        () => parseDescriptor(wrongChannel),
        FirmwareReleaseRejection.artifactChannelMismatch,
      );
    });

    test('exposes stable rejection codes', () {
      final codes = FirmwareReleaseRejection.values
          .map((reason) => reason.code)
          .toList();

      expect(codes.toSet(), hasLength(codes.length));
      for (final code in codes) {
        expect(
          RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(code),
          isTrue,
          reason: code,
        );
      }
    });
  });

  group('FirmwareReleaseManifest', () {
    test('requires exactly one application image', () {
      final empty = validManifestJson()..['artifacts'] = <Object?>[];
      expectRejection(
        () => parseManifest(empty),
        FirmwareReleaseRejection.manifestArtifactCount,
      );

      final twoImages = validManifestJson();
      (twoImages['artifacts'] as List<Object?>).add(validArtifactJson());
      expectRejection(
        () => parseManifest(twoImages),
        FirmwareReleaseRejection.manifestArtifactCount,
      );
    });

    test('rejects an unsupported manifest schema version', () {
      for (final version in [0, 2]) {
        final json = validManifestJson()..['schemaVersion'] = version;
        expectRejection(
          () => parseManifest(json),
          FirmwareReleaseRejection.unsupportedManifestSchemaVersion,
        );
      }
    });

    test('rejects archive metadata inside the inner manifest', () {
      final rootArchive = validManifestJson()
        ..['archive'] = <String, Object?>{'byteLength': 1};
      expectRejection(
        () => parseManifest(rootArchive),
        FirmwareReleaseRejection.unknownField,
      );

      for (final forbidden in [
        'archive',
        'archiveSha256',
        'assetPath',
        'fileName',
      ]) {
        final json = validManifestJson();
        artifactOf(json)[forbidden] = 'forbidden';
        expectRejection(
          () => parseManifest(json),
          FirmwareReleaseRejection.unknownField,
        );
      }
    });

    test('rejects models outside the artifact family', () {
      for (final models in [
        <Object?>[],
        <Object?>['DE1CAFE'],
        <Object?>['Bengle'],
        <Object?>['DE1Pro', 'DE1Pro'],
        <Object?>[1358],
      ]) {
        final json = validManifestJson();
        artifactOf(json)['supportedModels'] = models;
        expectRejection(
          () => parseManifest(json),
          isIn([
            FirmwareReleaseRejection.invalidSupportedModels,
            FirmwareReleaseRejection.invalidFieldType,
          ]),
        );
      }

      final bengleModelOnDe1 = validManifestJson();
      artifactOf(bengleModelOnDe1)['supportedModels'] = <Object?>['Bengle'];
      expectRejection(
        () => parseManifest(bengleModelOnDe1),
        FirmwareReleaseRejection.invalidSupportedModels,
      );
    });

    test('rejects non-positive build and image byte length', () {
      for (final field in ['build', 'byteLength']) {
        for (final value in [0, -1]) {
          final json = validManifestJson();
          artifactOf(json)[field] = value;
          expectRejection(
            () => parseManifest(json),
            FirmwareReleaseRejection.invalidNumericMetadata,
          );
        }
      }
    });

    test('rejects a malformed image digest', () {
      for (final digest in [
        fixtureImageSha256.toUpperCase(),
        'abc',
        List.filled(65, 'a').join(),
      ]) {
        final json = validManifestJson();
        artifactOf(json)['sha256'] = digest;
        expectRejection(
          () => parseManifest(json),
          FirmwareReleaseRejection.invalidImageDigest,
        );
      }
    });

    test('requires a relative image path under images/', () {
      for (final path in [
        '',
        'provisional-image.bin',
        '/images/provisional-image.bin',
        r'images\provisional-image.bin',
        'images/../provisional-image.bin',
        'images/sub/../../provisional-image.bin',
        'assets/firmware/de1/provisional-image.bin',
        'images/',
        'https://example.invalid/images/provisional-image.bin',
      ]) {
        final json = validManifestJson();
        artifactOf(json)['imagePath'] = path;
        expectRejection(
          () => parseManifest(json),
          FirmwareReleaseRejection.invalidImagePath,
        );
      }

      expect(
        parseManifest(validManifestJson()).artifact.imagePath,
        'images/provisional-image.bin',
      );
      expect(
        parseManifest(
          validManifestJson()
            ..['artifacts'] = [
              validArtifactJson(imagePath: 'images/sub/provisional-image.bin'),
            ],
        ).artifact.imagePath,
        'images/sub/provisional-image.bin',
      );
    });

    test('rejects control code points in the image path', () {
      const rejected = <String, String>{
        'NUL': '\u0000',
        'LF': '\n',
        'DEL': '\u007f',
        'C1': '\u0085',
      };

      rejected.forEach((name, control) {
        final path = 'images/provisional-$control-image.bin';
        final manifest = validManifestJson();
        artifactOf(manifest)['imagePath'] = path;
        expectRejection(
          () => FirmwareReleaseManifest.parse(
            jsonEncode(manifest),
            imageFormatProfiles: provisionalImageFormatProfiles,
          ),
          FirmwareReleaseRejection.invalidImagePath,
          reason: '$name manifest',
        );

        final descriptor = validDescriptorJson();
        artifactOf(manifestOf(descriptor))['imagePath'] = path;
        expectRejection(
          () => FirmwareReleaseDescriptor.parse(
            jsonEncode(descriptor),
            imageFormatProfiles: provisionalImageFormatProfiles,
          ),
          FirmwareReleaseRejection.invalidImagePath,
          reason: '$name descriptor',
        );
      });

      expect(
        FirmwareReleaseManifest.parse(
          jsonEncode(
            validManifestJson()
              ..['artifacts'] = [
                validArtifactJson(
                  imagePath: 'images/sub/provisional-image.bin',
                ),
              ],
          ),
          imageFormatProfiles: provisionalImageFormatProfiles,
        ).artifact.imagePath,
        'images/sub/provisional-image.bin',
      );
    });

    test('requires a full source repository and full commit', () {
      for (final repository in [
        '',
        'decent-firmware',
        'decentespresso',
        'https://github.com/decentespresso/decent-firmware',
        'decentespresso/decent-firmware/tree/main',
      ]) {
        final json = validManifestJson();
        sourceOf(json)['repository'] = repository;
        expectRejection(
          () => parseManifest(json),
          FirmwareReleaseRejection.invalidSourceRepository,
        );
      }

      for (final commit in [
        '',
        'fedcba98',
        fixtureSourceCommit.toUpperCase(),
        '${fixtureSourceCommit}0',
        List.filled(40, 'z').join(),
      ]) {
        final json = validManifestJson();
        sourceOf(json)['commit'] = commit;
        expectRejection(
          () => parseManifest(json),
          FirmwareReleaseRejection.invalidSourceCommit,
        );
      }

      final withoutSource = validManifestJson();
      artifactOf(withoutSource).remove('source');
      expectRejection(
        () => parseManifest(withoutSource),
        FirmwareReleaseRejection.missingField,
      );
    });

    test('validates readback metadata through the format profile', () {
      final withoutReadback = validManifestJson();
      sourceOf(withoutReadback).remove('readback');
      expect(parseManifest(withoutReadback).artifact.source.readback, isNull);

      expect(
        parseManifest(validManifestJson()).artifact.source.readback,
        provisionalReadbackJson(),
      );

      final bitEncoded = validManifestJson();
      sourceOf(bitEncoded)['readback'] = provisionalReadbackJson(
        commitPrefixLength: fixtureSourceCommit.length,
        dirty: const <String, Object?>{'kind': 'bit', 'mask': 64},
      );
      expect(
        parseManifest(bitEncoded).artifact.source.readback,
        provisionalReadbackJson(
          commitPrefixLength: fixtureSourceCommit.length,
          dirty: const <String, Object?>{'kind': 'bit', 'mask': 64},
        ),
      );

      for (final readback in <Object?>[
        provisionalReadbackJson(commitPrefixLength: 0),
        provisionalReadbackJson(commitPrefixLength: 41),
        <String, Object?>{
          'commitPrefixLength': '7',
          'dirty': <String, Object?>{'kind': 'suffix', 'value': '-dirty'},
        },
        provisionalReadbackJson(dirty: const <String, Object?>{'kind': 'flag'}),
        provisionalReadbackJson(
          dirty: const <String, Object?>{'kind': 'suffix', 'value': ''},
        ),
        <String, Object?>{'sha256PrefixLength': 7},
        <String, Object?>{'commitPrefixLength': 7, 'sha256PrefixLength': 7},
        <String, Object?>{
          'commitPrefixLength': 7,
          'dirty': <String, Object?>{'kind': 'suffix', 'value': '-dirty'},
          'unknown': true,
        },
        <String, Object?>{
          'commitPrefixLength': 7,
          'dirty': <String, Object?>{'kind': 'suffix', 'value': 7},
        },
        'sha256:abc',
      ]) {
        final json = validManifestJson();
        sourceOf(json)['readback'] = readback;
        expectRejection(
          () => parseManifest(json),
          isIn([
            FirmwareReleaseRejection.invalidSourceReadback,
            FirmwareReleaseRejection.invalidFieldType,
            FirmwareReleaseRejection.unknownField,
          ]),
        );
      }
    });

    test('rejects unsupported image variants', () {
      final json = validManifestJson();
      artifactOf(json)['imageVariant'] = 'factory';
      expectRejection(
        () => parseManifest(json),
        FirmwareReleaseRejection.unsupportedImageVariant,
      );

      final withoutVariant = validManifestJson();
      artifactOf(withoutVariant).remove('imageVariant');
      expectRejection(
        () => parseManifest(withoutVariant),
        FirmwareReleaseRejection.missingField,
      );
    });

    test('is closed by default for family and format specific headers', () {
      expectRejection(
        () => parseManifest(validManifestJson(), imageFormatProfiles: const []),
        FirmwareReleaseRejection.unsupportedImageFormat,
      );
      expectRejection(
        () => parseManifest(
          validManifestJson(family: 'bengle'),
          imageFormatProfiles: const [ProvisionalDe1ImageFormatProfile()],
        ),
        FirmwareReleaseRejection.unsupportedImageFormat,
      );

      final unknownFormat = validManifestJson();
      artifactOf(unknownFormat)['imageFormat'] = 'de1';
      expectRejection(
        () => parseManifest(unknownFormat),
        FirmwareReleaseRejection.unsupportedImageFormat,
      );
    });

    test(
      'validates family specific header expectations against the profile',
      () {
        expect(
          parseManifest(
            validManifestJson(),
            imageFormatProfiles: provisionalImageFormatProfiles,
          ).artifact.header,
          provisionalDe1HeaderJson(),
        );
        expect(
          parseManifest(
            validManifestJson(family: 'bengle'),
            imageFormatProfiles: provisionalImageFormatProfiles,
          ).artifact.header,
          provisionalBengleHeaderJson(),
        );

        for (final header in <Object?>[
          <String, Object?>{},
          <String, Object?>{
            'provisionalBoardMarker': 0,
            'provisionalBodyByteCount': 400000,
            'provisionalCpuByteCount': 200000,
          },
          <String, Object?>{
            'provisionalBoardMarker': '1',
            'provisionalBodyByteCount': 400000,
            'provisionalCpuByteCount': 200000,
          },
          <String, Object?>{...provisionalBengleHeaderJson()},
          <String, Object?>{'provisionalBoardMarker': 1},
        ]) {
          final json = validManifestJson();
          artifactOf(json)['header'] = header;
          expectRejection(
            () => parseManifest(json),
            FirmwareReleaseRejection.invalidHeaderExpectation,
          );
        }

        final missingHeader = validManifestJson();
        artifactOf(missingHeader).remove('header');
        expectRejection(
          () => parseManifest(missingHeader),
          FirmwareReleaseRejection.missingField,
        );
      },
    );

    test('represents compatibility restrictions explicitly', () {
      final withoutCompatibility = validManifestJson();
      artifactOf(withoutCompatibility).remove('compatibility');
      expect(
        parseManifest(withoutCompatibility).artifact.compatibilityRestrictions,
        isNull,
      );

      final noRestrictions = validManifestJson();
      artifactOf(noRestrictions)['compatibility'] = <String, Object?>{
        'restrictions': <Object?>[],
      };
      expect(
        parseManifest(noRestrictions).artifact.compatibilityRestrictions,
        isEmpty,
      );
      expect(
        parseManifest(validManifestJson())
            .artifact
            .compatibilityRestrictions
            ?.single
            .reason,
        'Provisional fixture restriction.',
      );

      for (final restrictions in <Object?>[
        <Object?>[
          <String, Object?>{'code': 'dup', 'reason': 'First.'},
          <String, Object?>{'code': 'dup', 'reason': 'Second.'},
        ],
        <Object?>[
          <String, Object?>{'code': 'ok', 'reason': '   '},
        ],
        <Object?>[
          <String, Object?>{'code': 'NotACode', 'reason': 'Reason.'},
        ],
        <Object?>[
          <String, Object?>{'code': 'unknown_rule', 'reason': 'Reason.'},
        ],
      ]) {
        final json = validManifestJson();
        artifactOf(json)['compatibility'] = <String, Object?>{
          'restrictions': restrictions,
        };
        expectRejection(
          () => parseManifest(json),
          FirmwareReleaseRejection.invalidCompatibilityRestrictions,
        );
      }

      final unknownRestrictionField = validManifestJson();
      artifactOf(unknownRestrictionField)['compatibility'] = <String, Object?>{
        'restrictions': <Object?>[
          <String, Object?>{'code': 'ok', 'reason': 'Reason.', 'extra': true},
        ],
      };
      expectRejection(
        () => parseManifest(unknownRestrictionField),
        FirmwareReleaseRejection.unknownField,
      );

      final missingReason = validManifestJson();
      artifactOf(missingReason)['compatibility'] = <String, Object?>{
        'restrictions': <Object?>[
          <String, Object?>{'code': 'ok'},
        ],
      };
      expectRejection(
        () => parseManifest(missingReason),
        FirmwareReleaseRejection.missingField,
      );

      final unknownCompatibilityField = validManifestJson();
      artifactOf(unknownCompatibilityField)['compatibility'] =
          <String, Object?>{'restrictions': <Object?>[], 'force': true};
      expectRejection(
        () => parseManifest(unknownCompatibilityField),
        FirmwareReleaseRejection.unknownField,
      );
    });
  });

  group('descriptor and archive manifest equality', () {
    test('treats manifests as equal regardless of JSON key order', () {
      final descriptor = parseDescriptor(validDescriptorJson());
      final rootManifest = FirmwareReleaseManifest.parse(
        jsonEncode(_reversedKeys(validManifestJson())),
        imageFormatProfiles: provisionalImageFormatProfiles,
      );

      expect(descriptor.manifest.isSemanticallyEqualTo(rootManifest), isTrue);
      expect(
        () => descriptor.manifest.verifyEquals(rootManifest),
        returnsNormally,
      );
    });

    test('rejects a changed manifest field', () {
      final descriptor = parseDescriptor(validDescriptorJson());
      final changed = validManifestJson();
      artifactOf(changed)['build'] = 1359;
      final rootManifest = parseManifest(changed);

      expect(descriptor.manifest.isSemanticallyEqualTo(rootManifest), isFalse);
      expectRejection(
        () => descriptor.manifest.verifyEquals(rootManifest),
        FirmwareReleaseRejection.manifestMismatch,
      );
    });

    test('rejects a reordered supported model array', () {
      final descriptor = parseDescriptor(validDescriptorJson());
      final reordered = validManifestJson();
      artifactOf(reordered)['supportedModels'] = <Object?>['DE1XL', 'DE1Pro'];

      expect(
        descriptor.manifest.isSemanticallyEqualTo(parseManifest(reordered)),
        isFalse,
      );
      expectRejection(
        () => descriptor.manifest.verifyEquals(parseManifest(reordered)),
        FirmwareReleaseRejection.manifestMismatch,
      );
    });

    test('rejects a changed supported model set', () {
      final descriptor = parseDescriptor(validDescriptorJson());
      final fewer = validManifestJson();
      artifactOf(fewer)['supportedModels'] = <Object?>['DE1Pro'];

      expectRejection(
        () => descriptor.manifest.verifyEquals(parseManifest(fewer)),
        FirmwareReleaseRejection.manifestMismatch,
      );
    });
  });
}

FirmwareReleaseDescriptor parseDescriptor(Map<String, Object?> json) =>
    FirmwareReleaseDescriptor.fromJson(
      json,
      imageFormatProfiles: provisionalImageFormatProfiles,
    );

FirmwareReleaseManifest parseManifest(
  Map<String, Object?> json, {
  Iterable<FirmwareImageFormatProfile> imageFormatProfiles =
      provisionalImageFormatProfiles,
}) => FirmwareReleaseManifest.fromJson(
  json,
  imageFormatProfiles: imageFormatProfiles,
);

Map<String, Object?> archiveOf(Map<String, Object?> descriptor) =>
    descriptor['archive']! as Map<String, Object?>;

Map<String, Object?> manifestOf(Map<String, Object?> descriptor) =>
    descriptor['manifest']! as Map<String, Object?>;

Map<String, Object?> artifactOf(Map<String, Object?> manifest) =>
    (manifest['artifacts']! as List<Object?>).first as Map<String, Object?>;

Map<String, Object?> sourceOf(Map<String, Object?> manifest) =>
    artifactOf(manifest)['source']! as Map<String, Object?>;

void expectRejection(
  dynamic Function() action,
  Object expectedReason, {
  String? reason,
}) {
  expect(
    action,
    throwsA(
      isA<FirmwareReleaseFormatException>().having(
        (error) => error.reason,
        'reason',
        expectedReason,
      ),
    ),
    reason: reason,
  );
}

Object? _reversedKeys(Object? node) {
  if (node is Map) {
    final entries = node.entries.toList().reversed;
    return <String, Object?>{
      for (final entry in entries)
        entry.key as String: _reversedKeys(entry.value),
    };
  }
  if (node is List) {
    return <Object?>[for (final item in node) _reversedKeys(item)];
  }
  return node;
}
