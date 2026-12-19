import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_dispatch_metrics.dart';

void main() {
  test('nearest ranks roll over but session counters retain slow events', () {
    final stats = PluginDispatchMetrics();
    expect(stats.toJson()['p50Us'], isNull);
    stats.record(10000);
    for (var i = 1; i <= 1024; i++) {
      stats.record(i);
    }
    expect(stats.toJson(), {
      'count': 1025,
      'totalUs': 534800,
      'maxUs': 10000,
      'atLeast10ms': 1,
      'p50Us': 512,
      'p95Us': 973,
      'p99Us': 1014,
    });
  });
}
