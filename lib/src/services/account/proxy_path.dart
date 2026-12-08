String? canonicalProxyPathOrNull(String path) {
  var remaining = path.trim();
  while (remaining.startsWith('/')) {
    remaining = remaining.substring(1);
  }
  final segments = <String>[];
  for (final rawSegment in remaining.split('/')) {
    if (rawSegment.isEmpty) return null;
    final String segment;
    try {
      segment = _decodePathSegment(rawSegment);
    } catch (_) {
      return null;
    }
    if (segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains(r'\')) {
      return null;
    }
    segments.add(segment);
  }
  return segments.join('/');
}

String _decodePathSegment(String rawSegment) {
  var segment = rawSegment;
  for (var i = 0; i < 3; i++) {
    final decoded = Uri.decodeComponent(segment);
    if (decoded == segment) {
      return decoded;
    }
    segment = decoded;
  }
  return segment;
}
