import 'dart:typed_data';

/// One synchronous stateUpdate timing series. Sort only on diagnostic reads.
final class PluginDispatchMetrics {
  final _recent = Int64List(1024);
  int _count = 0;
  int _totalUs = 0;
  int _maxUs = 0;
  int _atLeast10ms = 0;

  void record(int us) {
    _recent[_count % _recent.length] = us;
    _count++;
    _totalUs += us;
    if (us > _maxUs) _maxUs = us;
    if (us >= 10000) _atLeast10ms++;
  }

  Map<String, int?> toJson() {
    final sorted = _recent.sublist(0, _count.clamp(0, _recent.length))..sort();
    int? percentile(int p) =>
        sorted.isEmpty ? null : sorted[(sorted.length * p / 100).ceil() - 1];
    return {
      'count': _count,
      'totalUs': _totalUs,
      'maxUs': _maxUs,
      'atLeast10ms': _atLeast10ms,
      'p50Us': percentile(50),
      'p95Us': percentile(95),
      'p99Us': percentile(99),
    };
  }
}
