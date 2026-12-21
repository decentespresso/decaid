import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_dispatch_metrics.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

import 'plugin_test_helpers.dart';

void main() {
  test('each authorized plugin receives one update per broadcast with timing off and on', () async {
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    addTearDown(manager.dispose);
    const ids = ['first.plugin', 'second.plugin'];
    for (final id in ids) {
      await manager.loadPlugin(
        id: id,
        manifest: testManifest(
          id,
          permissions: {PluginPermissions.eventsMachine},
        ),
        settings: const {},
        jsCode:
            '''
          function createPlugin(host) {
            globalThis.updates = [];
            return {id: "$id", onEvent(event) {
              if (event.name === 'stateUpdate') globalThis.updates.push(event.payload.tick);
            }};
          }''',
      );
    }

    for (final enabled in [false, true]) {
      manager.dispatchMetricsEnabled = enabled;
      manager.broadcastEvent('stateUpdate', {'tick': enabled ? 2 : 1});
      final snapshot = manager.dispatchMetricsSnapshot();
      for (final id in ids) {
        final received = manager
            .jsRealmOf(id)
            .evaluate('JSON.stringify(globalThis.updates)');
        expect(received.stringResult, enabled ? '[1,2]' : '[1]', reason: id);
      }
      if (enabled) {
        expect(snapshot['broadcast']['count'], 1);
        expect(snapshot['plugins'].keys, unorderedEquals(ids));
        for (final id in ids) {
          expect(snapshot['plugins'][id]['count'], 1, reason: id);
        }
      } else {
        expect(snapshot, {'enabled': false});
      }
    }
  });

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
