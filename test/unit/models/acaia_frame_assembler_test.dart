import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/impl/acaia/acaia_frame_assembler.dart';

List<int> _frame(int type, List<int> payload) {
  final body = [payload.length + 1, ...payload];
  final checksum = AcaiaFrameAssembler.checksum(body, 0, body.length);
  return [0xEF, 0xDD, type, ...body, checksum.even, checksum.odd];
}

void _expectFrame(AcaiaAssemblerOutput output, List<int> frame) {
  expect(output.frame, frame);
  expect(output.error, isNull);
}

void _expectError(AcaiaAssemblerOutput output, String error) {
  expect(output.frame, isNull);
  expect(output.error, error);
}

void main() {
  test('reports full frames and keeps a trailing header byte', () {
    final assembler = AcaiaFrameAssembler();
    final frame = _frame(0x08, [0x03, 0x5D, 0x02]);

    expect(assembler.feed([0x99, 0xEF]), isEmpty);
    final outputs = assembler.feed([0xDD, ...frame.sublist(2)]);
    expect(outputs, hasLength(1));
    _expectFrame(outputs.single, frame);
  });

  test('neither keeps a consumed checksum EF nor looks past a valid frame', () {
    final assembler = AcaiaFrameAssembler();
    final frame = [
      0xEF,
      0xDD,
      0x0C,
      0x08,
      0x05,
      0x00,
      0xEA,
      0x00,
      0x00,
      0x06,
      0x00,
      0x0E,
      0xEF,
    ];
    final trailing = _frame(0x0C, [0x05, 0xA4, 0x01, 0x00, 0x00, 0x01, 0x00]);

    final outputs = assembler.feed(frame);
    expect(outputs, hasLength(1));
    _expectFrame(outputs.single, frame);
    expect(assembler.feed(trailing.sublist(1)), isEmpty);
  });

  test('skips unlisted types and rescans after the header', () {
    final assembler = AcaiaFrameAssembler();
    final inner = _frame(0x0C, [0x05, 0xA4, 0x01, 0x00, 0x00, 0x01, 0x00]);
    final outer = _frame(0x0B, [0x01, ...inner]);

    final outputs = assembler.feed(outer);
    expect(outputs, hasLength(1));
    _expectFrame(outputs.single, inner);
  });

  test('reports length and checksum failures then rescans', () {
    final valid = _frame(0x08, [0x03, 0x5D, 0x02]);
    final corrupt = [...valid]..[valid.length - 1] ^= 0x01;
    final assembler = AcaiaFrameAssembler();

    final lengthOutputs = assembler.feed([0xEF, 0xDD, 0x0C, 0x00, ...valid]);
    expect(lengthOutputs, hasLength(2));
    _expectError(lengthOutputs[0], 'length');
    _expectFrame(lengthOutputs[1], valid);

    final checksumOutputs = assembler.feed([...corrupt, ...valid]);
    expect(checksumOutputs, hasLength(2));
    _expectError(checksumOutputs[0], 'checksum');
    _expectFrame(checksumOutputs[1], valid);
  });

  test('uses a fixed two-byte payload for timer frames', () {
    final assembler = AcaiaFrameAssembler();
    const timer = [0xEF, 0xDD, 0x0D, 0x05, 0x02, 0x05, 0x02];
    final weight = _frame(0x0C, [0x05, 0xA4, 0x01, 0x00, 0x00, 0x01, 0x00]);

    final outputs = assembler.feed([...timer, ...weight]);
    expect(outputs, hasLength(2));
    _expectFrame(outputs[0], timer);
    _expectFrame(outputs[1], weight);
  });

  test('accepts a declared length of 255 once 260 bytes arrive', () {
    final assembler = AcaiaFrameAssembler();
    final frame = _frame(0x0C, List<int>.filled(254, 0));

    expect(frame, hasLength(260));
    expect(assembler.feed(frame.sublist(0, 259)), isEmpty);
    final outputs = assembler.feed(frame.sublist(259));
    expect(outputs, hasLength(1));
    _expectFrame(outputs.single, frame);
  });
}
