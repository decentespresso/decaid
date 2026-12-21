import 'dart:convert';
import 'dart:typed_data';

List<String> decodeSerialDiscoveryText(Iterable<List<int>> captures) {
  final text = StringBuffer();
  final decoder = const Utf8Decoder(allowMalformed: true)
      .startChunkedConversion(StringConversionSink.fromStringSink(text));
  for (final capture in captures) {
    decoder.add(capture);
  }
  decoder.close();
  return text.toString().split('\n');
}

class SerialReadSession {
  final void Function(Uint8List) _onRaw;
  late final ByteConversionSink? _decoder;
  bool _closed = false;

  SerialReadSession({
    required this._onRaw,
    required void Function(String) onText,
    bool decodeUtf8Text = true,
  }) {
    _decoder = decodeUtf8Text
        ? const Utf8Decoder(allowMalformed: true).startChunkedConversion(
            _TextSink((text) {
              if (!_closed && text.isNotEmpty) onText(text);
            }),
          )
        : null;
  }

  void add(Uint8List bytes) {
    if (_closed) return;
    _onRaw(bytes);
    if (!_closed) _decoder?.add(bytes);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _decoder?.close();
  }
}

class _TextSink extends StringConversionSinkBase {
  final void Function(String) _emit;

  _TextSink(this._emit);

  @override
  void addSlice(String text, int start, int end, bool isLast) {
    _emit(text.substring(start, end));
    if (isLast) close();
  }

  @override
  void close() {}
}
