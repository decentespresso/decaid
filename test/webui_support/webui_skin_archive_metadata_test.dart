import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

void main() {
  group('skin manifest known-field validation', () {
    test('accepts a manifest that omits every optional field', () {
      expect(invalidSkinManifestField({'id': 'test.skin'}), isNull);
    });

    test('accepts null and string known fields', () {
      expect(
        invalidSkinManifestField({
          'id': 'test.skin',
          'name': 'Test Skin',
          'description': null,
          'version': '1.0.0',
        }),
        isNull,
      );
    });

    for (final field in ['id', 'name', 'description', 'version']) {
      test('reports a non-string $field', () {
        expect(
          invalidSkinManifestField({
            'id': 'test.skin',
            'name': 'Test Skin',
            field: 7,
          }),
          field,
        );
      });
    }

    test('reports the first known field that is not a string', () {
      expect(
        invalidSkinManifestField({
          'id': 'test.skin',
          'name': 7,
          'description': false,
        }),
        'name',
      );
    });
  });

  group('data descriptor reconciliation', () {
    const central = (
      crc32: 0x10203040,
      compressedSize: 21,
      uncompressedSize: 64,
    );

    test('accepts a descriptor that matches the central record', () {
      expect(
        cleanSkinDataDescriptorMatchesCentralDirectory(central, central),
        isTrue,
      );
    });

    test('rejects a descriptor whose CRC-32 differs', () {
      expect(
        cleanSkinDataDescriptorMatchesCentralDirectory((
          crc32: central.crc32 ^ 0x00000001,
          compressedSize: central.compressedSize,
          uncompressedSize: central.uncompressedSize,
        ), central),
        isFalse,
      );
    });

    test('rejects a descriptor whose compressed size differs', () {
      expect(
        cleanSkinDataDescriptorMatchesCentralDirectory((
          crc32: central.crc32,
          compressedSize: central.compressedSize + 1,
          uncompressedSize: central.uncompressedSize,
        ), central),
        isFalse,
      );
    });

    test('rejects a descriptor whose uncompressed size differs', () {
      expect(
        cleanSkinDataDescriptorMatchesCentralDirectory((
          crc32: central.crc32,
          compressedSize: central.compressedSize,
          uncompressedSize: central.uncompressedSize - 1,
        ), central),
        isFalse,
      );
    });
  });
}
