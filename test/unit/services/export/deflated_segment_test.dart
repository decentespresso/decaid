import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDecoder, getCrc32;
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/export/deflated_segment.dart';
import 'package:reaprime/src/services/export/streaming_zip_writer.dart';

void main() {
  final random = Random(7);
  Uint8List data(int length) =>
      Uint8List.fromList(List.generate(length, (i) => random.nextInt(12) + 65));

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('segment-'));
  tearDown(() => dir.delete(recursive: true));

  test('combined checksums match one pass over the joined data', () {
    for (final (a, b) in [(0, 0), (0, 9), (9, 0), (1, 1), (4096, 70001)]) {
      final first = data(a);
      final second = data(b);
      expect(
        combineCrc32(getCrc32(first), getCrc32(second), b),
        getCrc32([...first, ...second]),
        reason: '$a + $b bytes',
      );
    }
  });

  test('segments and plain writes mix in one valid entry', () async {
    final writer = await StreamingZipWriter.create(
      destination: File('${dir.path}/mixed.zip'),
      compressionLevel: 6,
    );
    final repeated = data(40000);
    final parts = [
      utf8.encode('['),
      repeated,
      utf8.encode(','),
      repeated,
      Uint8List(0),
      data(300000),
      utf8.encode(']'),
    ];
    final entry = writer.addEntry('mixed.json');
    for (final (i, part) in parts.indexed) {
      i.isOdd
          ? entry.writeDeflated(DeflatedSegment.compress(part))
          : entry.write(part);
    }
    entry.close();
    final onlySegments = writer.addEntry('segments.json');
    onlySegments.writeDeflated(DeflatedSegment.compress(repeated));
    onlySegments.writeDeflated(DeflatedSegment.compress(Uint8List(0)));
    onlySegments.close();
    writer.addEntry('empty.json').close();
    await writer.close();

    final archive = ZipDecoder().decodeBytes(
      await writer.file.readAsBytes(),
      verify: true,
    );
    expect(archive.findFile('mixed.json')!.content, [
      for (final part in parts) ...part,
    ]);
    expect(archive.findFile('segments.json')!.content, repeated);
    expect(archive.findFile('empty.json')!.content, isEmpty);
  });

  test('segments count toward the uncompressed limits', () async {
    final writer = await StreamingZipWriter.create(
      destination: File('${dir.path}/limit.zip'),
      compressionLevel: 6,
      maxEntryUncompressedBytes: 1000,
    );
    final entry = writer.addEntry('large.json');
    entry.writeDeflated(DeflatedSegment.compress(Uint8List(900)));
    expect(
      () => entry.writeDeflated(DeflatedSegment.compress(Uint8List(200))),
      throwsA(isA<ZipWriteException>()),
    );
    await writer.abort();
  });
}
