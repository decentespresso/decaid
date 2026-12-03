import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_types.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';

import 'plugin_test_helpers.dart';

const _pluginId = 'storage.v2';

class _ControlledStore extends FakeKeyValueStoreService {
  Future<Object?> Function(String namespace, String key)? onGet;
  Future<void> Function(String namespace, String key, Object value)? onSet;
  String Function(String namespace)? identity;

  @override
  String namespaceIdentity(String namespace) =>
      identity?.call(namespace) ?? super.namespaceIdentity(namespace);

  @override
  Future<Object?> get({String namespace = 'default', required String key}) =>
      onGet?.call(namespace, key) ?? super.get(namespace: namespace, key: key);

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) =>
      onSet?.call(namespace, key, value) ??
      super.set(namespace: namespace, key: key, value: value);

  Future<void> setDirect(String namespace, String key, Object value) =>
      super.set(namespace: namespace, key: key, value: value);
}

class _Harness {
  _Harness({int maxOutstanding = 32, int maxWaiting = 256})
    : store = _ControlledStore(),
      coordinator = StorageOperationCoordinator(
        limits: StorageOperationLimits(
          maxOutstandingPerNamespace: maxOutstanding,
          maxWaitingPerNamespace: maxWaiting,
        ),
      ) {
    manager = PluginManager(kvStore: store, storageCoordinator: coordinator);
    _subscription = manager.emitStream.listen((event) {
      events.add({'name': event['event'], 'payload': event['payload']});
    });
  }

  final _ControlledStore store;
  final StorageOperationCoordinator coordinator;
  late final PluginManager manager;
  late final StreamSubscription<Map<String, dynamic>> _subscription;
  final List<Map<String, dynamic>> events = [];

  Future<void> load({
    Set<PluginPermissions> permissions = const {
      PluginPermissions.emit,
      PluginPermissions.pluginStorage,
    },
    String onUnload = '',
  }) => manager.loadPlugin(
    id: _pluginId,
    manifest: testManifest(_pluginId, permissions: permissions),
    settings: const {},
    jsCode:
        '''
      function createPlugin(host) {
        return {
          id: "$_pluginId",
          onLoad() {
            host.emit("loaded", {
              generation: globalThis.__generationCounter =
                (globalThis.__generationCounter || 0) + 1,
              storageVersion: host.storageVersion ?? null
            });
          },
          onUnload() { $onUnload },
          onEvent(event) {
            if (event.name === "commands") {
              event.payload.list.forEach((command) => host.storage(command));
              return;
            }
            if (event.name === "command") {
              try {
                host.storage(event.payload);
              } catch (error) {
                host.emit("thrown", { name: error.name });
              }
              return;
            }
            if (event.name.startsWith("storage")) {
              host.emit(event.name, event.payload ?? null);
            }
          }
        };
      }
    ''',
  );

  void command(Map<String, dynamic> command) =>
      manager.dispatchEvent(_pluginId, 'command', command);

  void commands(List<Map<String, dynamic>> list) =>
      manager.dispatchEvent(_pluginId, 'commands', {'list': list});

  List<Map<String, dynamic>> named(String name) => [
    for (final event in events)
      if (event['name'] == name) Map<String, dynamic>.from(event['payload']),
  ];

  Future<void> settle([Duration duration = const Duration(milliseconds: 20)]) =>
      // real-time-test: virtual time; storageTest drives fakeAsync elapse
      Future<void>.delayed(duration);

  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 3000 && !condition(); i++) {
      await settle(const Duration(milliseconds: 10));
    }
    expect(condition(), isTrue);
  }

  Future<void> dispose() async {
    await manager.dispose();
    unawaited(_subscription.cancel());
  }
}

Map<String, dynamic> _read(int requestId, String key) => {
  'type': 'read',
  'key': key,
  'version': 2,
  'requestId': requestId,
};

Map<String, dynamic> _write(int requestId, String key, Object? data) => {
  'type': 'write',
  'key': key,
  'data': data,
  'version': 2,
  'requestId': requestId,
};

void main() {
  late _Harness harness;

  void storageTest(String description, Future<void> Function() body) {
    test(description, () {
      fakeAsync((async) {
        Object? failure;
        StackTrace? trace;
        var done = false;
        () async {
          harness = _Harness();
          await harness.load();
          try {
            await body();
          } finally {
            await harness.dispose();
          }
        }().then(
          (_) => done = true,
          onError: (Object error, StackTrace stackTrace) {
            failure = error;
            trace = stackTrace;
            done = true;
          },
        );
        for (var i = 0; i < 60000 && !done; i++) {
          async.elapse(const Duration(milliseconds: 10));
        }
        if (failure != null) Error.throwWithStackTrace(failure!, trace!);
        expect(done, isTrue);
      });
    });
  }

  storageTest('advertises the storage protocol version', () async {
    await harness.waitFor(() => harness.named('loaded').isNotEmpty);
    expect(harness.named('loaded').single['storageVersion'], 2);
  });

  storageTest('correlates reads, missing-key reads and writes', () async {
    await harness.store.set(namespace: _pluginId, key: 'present', value: 'v');
    final generation = harness.manager.pluginGeneration(_pluginId);

    harness.command(_read(0, 'present'));
    harness.command(_read(1, 'missing'));
    harness.command(_write(2, 'saved', {'a': 1}));
    await harness.waitFor(() => harness.named('storageResult').length == 3);

    final results = {
      for (final r in harness.named('storageResult')) r['requestId']: r,
    };
    expect(results[0], {
      'requestId': 0,
      'operation': 'read',
      'generation': generation,
      'ok': true,
      'value': 'v',
    });
    expect(results[1], {
      'requestId': 1,
      'operation': 'read',
      'generation': generation,
      'ok': true,
      'value': null,
    });
    expect(results[2], {
      'requestId': 2,
      'operation': 'write',
      'generation': generation,
      'ok': true,
    });
    expect(await harness.store.get(namespace: _pluginId, key: 'saved'), {
      'a': 1,
    });
    expect(harness.named('storageRead'), isEmpty);
    expect(harness.named('storageWrite'), isEmpty);
  });

  storageTest('legacy commands keep their events and payloads', () async {
    await harness.store.set(namespace: _pluginId, key: 'k', value: 'v');

    harness.command({'type': 'read', 'key': 'k', 'namespace': 'ignored'});
    harness.command({
      'type': 'write',
      'key': 'w',
      'namespace': 'ignored',
      'data': {'x': 1},
    });
    await harness.waitFor(
      () =>
          harness.named('storageRead').isNotEmpty &&
          harness.events.any((e) => e['name'] == 'storageWrite'),
    );

    expect(harness.named('storageRead').single, {'key': 'k', 'value': 'v'});
    expect(
      harness.events.firstWhere((e) => e['name'] == 'storageWrite')['payload'],
      {'x': 1},
    );
    expect(await harness.store.get(namespace: _pluginId, key: 'w'), {'x': 1});
    expect(await harness.store.get(namespace: 'ignored', key: 'w'), isNull);
    expect(harness.named('storageResult'), isEmpty);
  });

  storageTest(
    'backend failures return a bounded error without internals',
    () async {
      harness.store.onGet = (_, _) async =>
          throw StateError('secret token at /data/user');
      harness.store.onSet = (_, _, _) async =>
          throw StateError('secret token at /data/user');

      harness.command(_read(1, 'k'));
      harness.command(_write(2, 'k', 'stored-secret'));
      harness.command({'type': 'read', 'key': 'legacy'});
      await harness.waitFor(() => harness.named('storageResult').length == 2);
      await harness.settle();

      for (final result in harness.named('storageResult')) {
        expect(result['ok'], isFalse);
        expect(result['error'], {
          'code': 'storage_error',
          'message': StorageErrorCode.storageError.message,
        });
        expect(result.toString(), isNot(contains('secret')));
      }
      expect(harness.named('storageRead'), isEmpty);
    },
  );

  storageTest(
    'reads that cannot be serialized fail once without the value',
    () async {
      final logs = <String>[];
      final subscription = Logger.root.onRecord.listen(
        (record) => logs.add('${record.message}${record.error ?? ''}'),
      );
      addTearDown(subscription.cancel);
      harness.store.onGet = (_, _) async => double.infinity;
      final generation = harness.manager.pluginGeneration(_pluginId);

      harness.command(_read(1, 'k'));
      harness.command({'type': 'read', 'key': 'legacy'});
      await harness.waitFor(() => harness.named('storageResult').isNotEmpty);
      await harness.settle();

      expect(harness.named('storageResult'), [
        {
          'requestId': 1,
          'operation': 'read',
          'generation': generation,
          'ok': false,
          'error': StorageErrorCode.storageError.toJson(),
        },
      ]);
      expect(harness.named('storageRead'), isEmpty);
      expect(logs.where((log) => log.contains('Plugin storage')), [
        'Plugin storage read failed for $_pluginId: storage_error',
      ]);
      expect(logs.join('\n'), isNot(contains('Infinity')));
    },
  );

  storageTest('never-settling reads and writes time out', () async {
    harness.store.onGet = (_, _) => Completer<Object?>().future;
    harness.store.onSet = (_, _, _) => Completer<void>().future;

    harness.command(_read(1, 'k'));
    harness.command(_write(2, 'k', 1));
    await harness.waitFor(() => harness.named('storageResult').length == 2);

    final codes = {
      for (final r in harness.named('storageResult'))
        r['requestId']: r['error']['code'],
    };
    expect(codes, {1: 'timeout', 2: 'write_indeterminate'});
    expect(harness.coordinator.isQuarantined(_pluginId, 'k'), isTrue);

    harness.command(_write(3, 'k', 2));
    await harness.waitFor(() => harness.named('storageResult').length == 3);
    expect(harness.named('storageResult').last['error']['code'], 'quarantined');
  });

  storageTest(
    'concurrent requests settle out of order with their own IDs',
    () async {
      final gates = {'a': Completer<void>(), 'b': Completer<void>()};
      harness.store.onGet = (_, key) async {
        await gates[key]!.future;
        return 'value-$key';
      };

      harness.command(_read(10, 'a'));
      harness.command(_read(11, 'b'));
      await harness.settle();
      gates['b']!.complete();
      await harness.waitFor(() => harness.named('storageResult').length == 1);
      gates['a']!.complete();
      await harness.waitFor(() => harness.named('storageResult').length == 2);

      expect(
        harness
            .named('storageResult')
            .map((r) => (r['requestId'], r['value']))
            .toList(),
        [(11, 'value-b'), (10, 'value-a')],
      );
    },
  );

  storageTest('duplicate, lower and malformed IDs produce no result', () async {
    harness.command(_read(5, 'k'));
    await harness.waitFor(() => harness.named('storageResult').length == 1);

    harness.command(_read(5, 'k'));
    harness.command(_read(4, 'k'));
    for (final id in [-1, 1.5, 9007199254740992, '6', null]) {
      harness.command({..._read(0, 'k'), 'requestId': id});
    }
    await harness.settle(const Duration(milliseconds: 100));
    expect(harness.named('storageResult').map((r) => r['requestId']), [5]);

    harness.command(_read(6, 'k'));
    await harness.waitFor(() => harness.named('storageResult').length == 2);
  });

  storageTest(
    'invalid commands with a valid ID return invalid_command',
    () async {
      harness.command({
        'type': 'delete',
        'key': 'k',
        'version': 2,
        'requestId': 1,
      });
      harness.command({'type': 'read', 'version': 2, 'requestId': 2});
      harness.command(_write(3, 'k', null));
      await harness.waitFor(() => harness.named('storageResult').length == 3);

      for (final result in harness.named('storageResult')) {
        expect(result['ok'], isFalse);
        expect(result['error']['code'], 'invalid_command');
      }
      expect(harness.named('storageResult').first['operation'], isNull);
    },
  );

  storageTest('commands without version 2 stay on the legacy path', () async {
    await harness.store.set(namespace: _pluginId, key: 'k', value: 'v');
    for (final version in [null, '2', 2.5, 0, 1, 3]) {
      harness.command({
        'type': 'read',
        'key': 'k',
        'version': version,
        'requestId': 1,
      });
    }
    await harness.waitFor(() => harness.named('storageRead').length == 6);
    await harness.settle(const Duration(milliseconds: 100));

    expect(
      harness.named('storageRead'),
      everyElement({'key': 'k', 'value': 'v'}),
    );
    expect(harness.named('storageResult'), isEmpty);
  });

  test('version 2 is recognised when the bridge decodes it as a double', () {
    expect(PluginStorageCommand.isVersioned({'version': 2.0}), isTrue);
    expect(PluginStorageCommand.isVersioned({'version': 2}), isTrue);
    expect(PluginStorageCommand.isVersioned({'version': 2.5}), isFalse);
    expect(PluginStorageCommand.isVersioned({'version': '2'}), isFalse);
  });

  storageTest(
    'unload and reload stay bounded when the backend never settles',
    () async {
      harness.store.onGet = (_, _) => Completer<Object?>().future;
      harness.store.onSet = (_, _, _) => Completer<void>().future;
      harness.command(_read(1, 'k'));
      harness.command({'type': 'write', 'key': 'legacy', 'data': 1});
      await harness.settle();

      final stopwatch = clock.stopwatch()..start();
      await harness.load();
      expect(stopwatch.elapsed, lessThanOrEqualTo(const Duration(seconds: 6)));
      harness.command(_write(2, 'k', 1));
      await harness.settle();
      stopwatch.reset();
      await harness.manager.unloadPlugin(_pluginId);
      expect(stopwatch.elapsed, lessThanOrEqualTo(const Duration(seconds: 6)));
      expect(harness.manager.loadedPlugins, isEmpty);
    },
  );

  storageTest('late completion after replacement reaches no runtime', () async {
    final read = Completer<Object?>();
    harness.store.onGet = (_, _) => read.future;
    harness.command(_read(1, 'k'));
    harness.command({'type': 'read', 'key': 'k'});
    await harness.settle();

    await harness.load();
    await harness.waitFor(() => harness.named('loaded').length == 2);
    harness.events.removeWhere((e) => e['name'] != 'loaded');

    read.complete('stale');
    await harness.settle(const Duration(milliseconds: 400));
    expect(harness.named('storageResult'), isEmpty);
    expect(harness.named('storageRead'), isEmpty);

    harness.store.onGet = null;
    harness.command(_read(1, 'k'));
    await harness.waitFor(() => harness.named('storageResult').length == 1);
    expect(
      harness.named('storageResult').single['generation'],
      harness.manager.pluginGeneration(_pluginId),
    );
  });

  storageTest('backend budget persists across generations', () async {
    await harness.dispose();
    harness = _Harness(maxOutstanding: 2);
    await harness.load();
    harness.store.onGet = (_, _) => Completer<Object?>().future;
    harness.command(_read(1, 'a'));
    harness.command({'type': 'read', 'key': 'b'});
    await harness.settle();
    expect(harness.coordinator.outstanding(_pluginId), 2);

    await harness.load();
    harness.store.onGet = null;
    harness.command(_read(1, 'c'));
    await harness.waitFor(() => harness.named('storageResult').isNotEmpty);
    expect(harness.named('storageResult').last['error']['code'], 'capacity');
  });

  storageTest(
    'a late old write cannot overwrite a newer generation write',
    () async {
      final oldWrite = Completer<void>();
      harness.store.onSet = (namespace, key, value) async {
        if (value == 'old') await oldWrite.future;
        await harness.store.setDirect(namespace, key, value);
      };
      harness.command(_write(1, 'k', 'old'));
      await harness.waitFor(() => harness.named('storageResult').isNotEmpty);
      expect(
        harness.named('storageResult').single['error']['code'],
        'write_indeterminate',
      );

      await harness.load();
      harness.events.clear();
      harness.command(_write(1, 'k', 'new'));
      await harness.waitFor(() => harness.named('storageResult').isNotEmpty);
      expect(
        harness.named('storageResult').single['error']['code'],
        'quarantined',
      );

      oldWrite.complete();
      await harness.waitFor(
        () => !harness.coordinator.isQuarantined(_pluginId, 'k'),
      );
      expect(harness.named('storageResult'), hasLength(1));
      harness.command(_write(2, 'k', 'new'));
      await harness.waitFor(() => harness.named('storageResult').length == 2);
      expect(harness.named('storageResult').last['ok'], isTrue);
      expect(await harness.store.get(namespace: _pluginId, key: 'k'), 'new');
    },
  );

  storageTest('unload-time legacy writes still persist', () async {
    await harness.load(
      onUnload: 'host.storage({type: "write", key: "bye", data: 7});',
    );
    await harness.load();
    expect(await harness.store.get(namespace: _pluginId, key: 'bye'), 7);
  });

  storageTest(
    'version 2 writes from onUnload persist without a result',
    () async {
      await harness.load(
        onUnload:
            'host.storage({type: "write", key: "bye", data: 8, '
            'version: 2, requestId: 1});',
      );
      await harness.load();
      expect(await harness.store.get(namespace: _pluginId, key: 'bye'), 8);
      await harness.settle();
      expect(harness.named('storageResult'), isEmpty);
    },
  );

  storageTest('legacy bursts over the budget wait instead of being '
      'dropped', () async {
    harness.store.onSet = (namespace, key, value) async {
      // real-time-test: virtual time; storageTest drives fakeAsync elapse
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await harness.store.setDirect(namespace, key, value);
    };
    harness.store.onGet = (_, key) async {
      // real-time-test: virtual time; storageTest drives fakeAsync elapse
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return 'value-$key';
    };
    harness.commands([
      for (var i = 0; i < 40; i++) {'type': 'write', 'key': 'k', 'data': i},
      for (var i = 0; i < 40; i++) {'type': 'read', 'key': 'r$i'},
    ]);
    List<Object?> writes() => [
      for (final event in harness.events)
        if (event['name'] == 'storageWrite') event['payload'],
    ];
    await harness.waitFor(
      () => writes().length == 40 && harness.named('storageRead').length == 40,
    );

    expect(writes(), [for (var i = 0; i < 40; i++) i]);
    harness.store.onGet = null;
    expect(await harness.store.get(namespace: _pluginId, key: 'k'), 39);
    expect(harness.coordinator.outstanding(_pluginId), 0);
  });

  storageTest(
    'legacy operations beyond the waiting bound are logged',
    () async {
      await harness.dispose();
      harness = _Harness(maxOutstanding: 1, maxWaiting: 1);
      await harness.load();
      final warnings = <String>[];
      final subscription = Logger.root.onRecord.listen((record) {
        if (record.level >= Level.WARNING) warnings.add(record.message);
      });
      addTearDown(subscription.cancel);
      harness.store.onSet = (_, _, _) => Completer<void>().future;

      harness.commands([
        for (var i = 0; i < 3; i++) {'type': 'write', 'key': 'k$i', 'data': i},
      ]);
      await harness.settle();
      expect(warnings, [
        'Plugin storage write failed for $_pluginId: capacity',
      ]);
    },
  );

  storageTest('keys Hive cannot store return invalid_key', () async {
    harness.command(_read(1, 'k' * 256));
    harness.command(_write(2, 'é' * 128, 1));
    await harness.waitFor(() => harness.named('storageResult').length == 2);
    expect(harness.named('storageResult').map((r) => r['error']['code']), [
      'invalid_key',
      'invalid_key',
    ]);
  });

  storageTest('maintenance rejects plugin access until released', () async {
    final release = Completer<void>();
    final maintenance = harness.coordinator.runMaintenance({
      _pluginId,
    }, () => release.future);
    await harness.settle();

    harness.command(_read(1, 'k'));
    await harness.waitFor(() => harness.named('storageResult').isNotEmpty);
    expect(
      harness.named('storageResult').single['error']['code'],
      'maintenance',
    );

    release.complete();
    await maintenance;
    harness.command(_read(2, 'k'));
    await harness.waitFor(() => harness.named('storageResult').length == 2);
    expect(harness.named('storageResult').last['ok'], isTrue);
  });

  storageTest('admission uses the store identity of the namespace', () async {
    harness.store.identity = (namespace) => 'box';
    final release = Completer<void>();
    final maintenance = harness.coordinator.runMaintenance({
      'box',
    }, () => release.future);
    await harness.settle();

    harness.command(_write(1, 'k', 'v'));
    await harness.waitFor(() => harness.named('storageResult').isNotEmpty);
    expect(
      harness.named('storageResult').single['error']['code'],
      'maintenance',
    );

    release.complete();
    await maintenance;
    harness.command(_write(2, 'k', 'v'));
    await harness.waitFor(() => harness.named('storageResult').length == 2);
    expect(harness.named('storageResult').last['ok'], isTrue);
  });

  storageTest(
    'missing permission keeps throwing for version 2 commands',
    () async {
      await harness.load(permissions: const {PluginPermissions.emit});
      harness.command(_read(1, 'k'));
      await harness.waitFor(() => harness.named('thrown').isNotEmpty);
      expect(harness.named('thrown').single['name'], 'PluginPermissionError');
      expect(harness.named('storageResult'), isEmpty);
    },
  );
}
