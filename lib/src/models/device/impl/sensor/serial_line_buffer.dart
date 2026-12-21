const int serialLineLengthLimit = 4096;

const int _newlineCodeUnit = 0x0A;

class SerialLineBuffer {
  final StringBuffer _pending = StringBuffer();
  bool _discarding = false;

  List<String> add(String chunk) {
    final lines = <String>[];
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      if (chunk.codeUnitAt(i) != _newlineCodeUnit) continue;
      final length = _pending.length + i - start;
      if (_discarding) {
        _discarding = false;
      } else if (length <= serialLineLengthLimit) {
        _pending.write(chunk.substring(start, i));
        lines.add(_pending.toString());
      }
      _pending.clear();
      start = i + 1;
    }
    if (_discarding || start >= chunk.length) return lines;
    if (_pending.length + chunk.length - start > serialLineLengthLimit) {
      _pending.clear();
      _discarding = true;
      return lines;
    }
    _pending.write(chunk.substring(start));
    return lines;
  }

  void reset() {
    _pending.clear();
    _discarding = false;
  }
}
