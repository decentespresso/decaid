typedef AcaiaAssemblerOutput = ({List<int>? frame, String? error});

class AcaiaFrameAssembler {
  static const _header = 0xEF;
  static const _headerSecond = 0xDD;
  static const _statusType = 0x08;
  static const _eventType = 0x0C;
  static const _timerType = 0x0D;
  static const _timerPayloadLength = 2;
  static const _checksumLength = 2;

  List<int> _buffer = const [];

  List<AcaiaAssemblerOutput> feed(List<int> bytes) {
    final data = [..._buffer, ...bytes];
    final outputs = <AcaiaAssemblerOutput>[];
    var cursor = 0;
    while (true) {
      final header = _findHeader(data, cursor);
      if (header < 0) {
        _buffer = cursor < data.length && data.last == _header
            ? [data.last]
            : const [];
        return outputs;
      }
      final afterHeader = header + 2;
      if (afterHeader >= data.length) {
        _buffer = data.sublist(header);
        return outputs;
      }
      final messageType = data[afterHeader];
      final int payloadLength;
      if (messageType == _statusType || messageType == _eventType) {
        final lengthIndex = afterHeader + 1;
        if (lengthIndex >= data.length) {
          _buffer = data.sublist(header);
          return outputs;
        }
        payloadLength = data[lengthIndex];
        if (payloadLength == 0) {
          outputs.add((frame: null, error: 'length'));
          cursor = afterHeader;
          continue;
        }
      } else if (messageType == _timerType) {
        payloadLength = _timerPayloadLength;
      } else {
        cursor = afterHeader;
        continue;
      }
      final frameEnd = header + 3 + payloadLength + _checksumLength;
      if (data.length < frameEnd) {
        _buffer = data.sublist(header);
        return outputs;
      }
      final payloadStart = header + 3;
      final checksum = AcaiaFrameAssembler.checksum(
        data,
        payloadStart,
        payloadLength,
      );
      if (data[payloadStart + payloadLength] != checksum.even ||
          data[payloadStart + payloadLength + 1] != checksum.odd) {
        outputs.add((frame: null, error: 'checksum'));
        cursor = afterHeader;
        continue;
      }
      outputs.add((
        frame: List<int>.unmodifiable(data.sublist(header, frameEnd)),
        error: null,
      ));
      cursor = frameEnd;
    }
  }

  void reset() {
    _buffer = const [];
  }

  static int _findHeader(List<int> data, int start) {
    for (var i = start; i + 1 < data.length; i++) {
      if (data[i] == _header && data[i + 1] == _headerSecond) return i;
    }
    return -1;
  }

  static ({int even, int odd}) checksum(List<int> data, int start, int length) {
    var even = 0;
    var odd = 0;
    for (var i = 0; i < length; i++) {
      if (i.isEven) {
        even = (even + data[start + i]) & 0xFF;
      } else {
        odd = (odd + data[start + i]) & 0xFF;
      }
    }
    return (even: even, odd: odd);
  }
}
