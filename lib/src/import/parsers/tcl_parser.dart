class TclParser {
  static Map<String, dynamic> parse(
    String input, {
    Set<String>? duplicateKeys,
    Set<String>? duplicateTopLevelKeys,
  }) {
    final lines = input.split('\n');
    final _Parser parser = _Parser(lines, duplicateKeys);
    return parser.parseBlock(
      endMarker: null,
      duplicateTopLevelKeys: duplicateTopLevelKeys,
    );
  }

  static List<String> splitList(String input) {
    return _Parser(const [])._tokenise(input).map((t) => t.value).toList();
  }
}

class _Parser {
  final List<String> _lines;
  int _pos = 0;

  final Set<String>? _duplicateKeys;

  _Parser(this._lines, [this._duplicateKeys]);

  Map<String, dynamic> parseBlock({
    required String? endMarker,
    Set<String>? duplicateTopLevelKeys,
  }) {
    final result = <String, dynamic>{};

    while (_pos < _lines.length) {
      final raw = _lines[_pos];
      final trimmed = raw.trim();

      if (endMarker != null && trimmed == endMarker) {
        _pos++;
        break;
      }

      _pos++;

      if (trimmed.isEmpty) continue;

      final keyEnd = _findKeyEnd(trimmed);
      if (keyEnd < 0) continue;

      final rawKey = trimmed.substring(0, keyEnd);
      final key = _unescapeKey(rawKey);
      final rest = trimmed.substring(keyEnd + 1).trim();

      if (result.containsKey(key)) {
        _duplicateKeys?.add(key);
        duplicateTopLevelKeys?.add(key);
      }
      if (rest == '{') {
        result[key] = _Parser(
          _consumeBlockBody(),
          _duplicateKeys,
        ).parseBlock(endMarker: null);
      } else if (rest.startsWith('{')) {
        final value = _completeBracedValue(rest);
        result[key] = value.endsWith('}')
            ? _parseBracedValue(value.substring(1, value.length - 1))
            : value;
      } else {
        result[key] = rest;
      }
    }

    return result;
  }

  List<String> _consumeBlockBody() {
    final body = <String>[];
    var depth = 1;
    while (_pos < _lines.length) {
      final line = _lines[_pos];
      _pos++;
      depth += _braceDepth(line);
      if (depth <= 0) break;
      body.add(line);
    }
    return body;
  }

  String _completeBracedValue(String first) {
    var depth = _braceDepth(first);
    if (depth <= 0) return first;

    final buf = StringBuffer(first);
    while (depth > 0 && _pos < _lines.length) {
      final line = _lines[_pos];
      _pos++;
      buf.write('\n');
      buf.write(line);
      depth += _braceDepth(line);
    }
    return buf.toString().trimRight();
  }

  int _braceDepth(String s) {
    var depth = 0;
    for (int i = 0; i < s.length; i++) {
      if (s[i] == r'\') {
        i++;
        continue;
      }
      if (s[i] == '{') depth++;
      if (s[i] == '}') depth--;
    }
    return depth;
  }

  int _findKeyEnd(String s) {
    for (int i = 0; i < s.length; i++) {
      if (s[i] == ' ' && (i == 0 || s[i - 1] != r'\')) {
        return i;
      }
    }
    return -1;
  }

  String _unescapeKey(String key) => key.replaceAll(r'\ ', ' ');

  dynamic _parseBracedValue(String inner) {
    if (inner.isEmpty) return '';

    final tokens = _tokenise(inner);

    if (tokens.isEmpty) return '';

    if (tokens.length == 1) {
      return tokens[0].value;
    }

    final allPlain = tokens.every((t) => !t.isBraced);
    if (allPlain) {
      final allNumeric = tokens.every((t) => double.tryParse(t.value) != null);
      if (allNumeric) {
        return tokens.map((t) => t.value).toList();
      }
    }

    final hasNestedBraces = tokens.any((t) => t.isBraced);
    final looksLikePairs =
        tokens.length.isEven &&
        (tokens.length >= 4 || hasNestedBraces) &&
        _indicesAre(tokens, isOdd: false, plain: true);

    if (looksLikePairs) {
      return _buildMapFromTokens(tokens);
    }

    return inner;
  }

  Map<String, dynamic> _buildMapFromTokens(List<_Token> tokens) {
    final map = <String, dynamic>{};
    for (int i = 0; i < tokens.length; i += 2) {
      final key = tokens[i].value;
      if (_duplicateKeys != null && map.containsKey(key)) {
        _duplicateKeys.add(key);
      }
      final valToken = tokens[i + 1];
      if (valToken.isBraced) {
        map[key] = _parseBracedValue(valToken.value);
      } else {
        map[key] = valToken.value;
      }
    }
    return map;
  }

  bool _indicesAre(
    List<_Token> tokens, {
    required bool isOdd,
    required bool plain,
  }) {
    for (int i = isOdd ? 1 : 0; i < tokens.length; i += 2) {
      if (plain && tokens[i].isBraced) return false;
    }
    return true;
  }

  List<_Token> _tokenise(String s) {
    final tokens = <_Token>[];
    int i = 0;
    final buf = StringBuffer();

    while (i < s.length) {
      final c = s[i];

      if (c == ' ') {
        if (buf.isNotEmpty) {
          tokens.add(_Token(buf.toString(), isBraced: false));
          buf.clear();
        }
        i++;
      } else if (c == '{') {
        final end = _findClosingBrace(s, i);
        if (end < 0) {
          buf.write(s.substring(i));
          i = s.length;
        } else {
          final inner = s.substring(i + 1, end);
          tokens.add(_Token(inner, isBraced: true));
          i = end + 1;
          if (i < s.length && s[i] == ' ') i++;
        }
      } else {
        buf.write(c);
        i++;
      }
    }

    if (buf.isNotEmpty) {
      tokens.add(_Token(buf.toString(), isBraced: false));
    }

    return tokens;
  }

  int _findClosingBrace(String s, int openIdx) {
    int depth = 0;
    for (int i = openIdx; i < s.length; i++) {
      if (s[i] == r'\') {
        i++;
        continue;
      }
      if (s[i] == '{') depth++;
      if (s[i] == '}') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }
}

class _Token {
  final String value;
  final bool isBraced;
  const _Token(this.value, {required this.isBraced});
}
