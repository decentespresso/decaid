import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

class DeflatedSegment {
  final Uint8List bytes;
  final int uncompressedLength;
  final int crc32;

  const DeflatedSegment._(this.bytes, this.uncompressedLength, this.crc32);

  factory DeflatedSegment.compress(
    Uint8List data, {
    int level = ZLibOption.defaultLevel,
  }) {
    if (data.isEmpty) return DeflatedSegment._(Uint8List(0), 0, 0);
    final filter = RawZLibFilter.deflateFilter(raw: true, level: level)
      ..process(data, 0, data.length);
    return DeflatedSegment._(drainFilter(filter), data.length, getCrc32(data));
  }

  static Uint8List drainFilter(RawZLibFilter filter, {bool end = false}) {
    final out = BytesBuilder(copy: false);
    while (true) {
      final chunk = filter.processed(flush: true, end: end);
      if (chunk == null) return out.takeBytes();
      out.add(chunk);
    }
  }
}

int combineCrc32(int first, int second, int secondLength) {
  if (secondLength == 0) return first;
  var operator = _square(_square(_oneZeroBit()));
  var crc = first;
  for (var length = secondLength; length != 0; length >>= 1) {
    operator = _square(operator);
    if (length & 1 != 0) crc = _apply(operator, crc);
  }
  return crc ^ second;
}

Uint32List _oneZeroBit() {
  final matrix = Uint32List(32)..[0] = 0xEDB88320;
  for (var i = 1; i < 32; i++) {
    matrix[i] = 1 << (i - 1);
  }
  return matrix;
}

Uint32List _square(Uint32List matrix) =>
    Uint32List.fromList([for (final row in matrix) _apply(matrix, row)]);

int _apply(Uint32List matrix, int vector) {
  var sum = 0;
  for (var i = 0, bits = vector; bits != 0; i++, bits >>= 1) {
    if (bits & 1 != 0) sum ^= matrix[i];
  }
  return sum;
}
