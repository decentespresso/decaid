import 'dart:async';
import 'dart:convert';

import 'package:bonsoir/bonsoir.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_discovery.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

import '../helpers/completing_cancel_stream.dart';
import 'plugin_test_helpers.dart';

class _FakeBonsoirAction extends BonsoirAction<BonsoirDiscoveryEvent>
    with ServiceResolver {
  _FakeBonsoirAction({
    required this.index,
    required this.platform,
    required this.type,
  });

  final int index;
  final _FakeBonsoirPlatform platform;
  final String type;
  final StreamController<BonsoirDiscoveryEvent> _controller =
      StreamController<BonsoirDiscoveryEvent>.broadcast(sync: true);
  final List<Completer<void>> _pendingResolves = [];
  final List<String> resolvedNames = [];
  bool _ready = false;
  bool _started = false;
  bool _stopped = false;
  int initializeCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  int resolveCalls = 0;
  int inFlightResolves = 0;
  int maxInFlightResolves = 0;
  bool failStop = false;
  bool stopFinished = false;
  Completer<void>? stopGate;

  void emitEvent(BonsoirDiscoveryEvent event) {
    if (!_controller.isClosed) _controller.add(event);
  }

  void completePendingResolves({bool fail = false}) {
    final pending = _pendingResolves.toList();
    _pendingResolves.clear();
    for (final resolve in pending) {
      if (resolve.isCompleted) continue;
      if (fail) {
        resolve.completeError(StateError('resolve failed'));
      } else {
        resolve.complete();
      }
    }
  }

  @override
  FutureOr<void> resolveService(BonsoirService service) {
    resolveCalls++;
    resolvedNames.add(service.name);
    inFlightResolves++;
    if (inFlightResolves > maxInFlightResolves) {
      maxInFlightResolves = inFlightResolves;
    }
    final resolve = Completer<void>();
    _pendingResolves.add(resolve);
    return resolve.future.whenComplete(() {
      inFlightResolves--;
      _pendingResolves.remove(resolve);
    });
  }

  @override
  bool supportsMdnsHostname() => false;

  @override
  Stream<BonsoirDiscoveryEvent>? get eventStream =>
      _ready ? CompletingCancelStream(_controller) : null;

  @override
  bool get isReady => _ready && !_stopped;

  @override
  bool get isStopped => _stopped;

  @override
  Future<void> initialize() async {
    initializeCalls++;
    platform.record('initialize:$index');
    if (platform.hangInitializeFirst && index == 0) {
      return Completer<void>().future;
    }
    _ready = true;
    platform.notify();
  }

  @override
  Future<void> start() async {
    startCalls++;
    platform.record('start:$index');
    if (platform.hangStartFirst && index == 0) {
      return Completer<void>().future;
    }
    _started = true;
    platform.active++;
    if (platform.active > platform.maxActive) {
      platform.maxActive = platform.active;
    }
    final service = platform.serviceOnStart;
    if (service != null) {
      scheduleMicrotask(() {
        if (!_controller.isClosed) {
          _controller.add(
            BonsoirDiscoveryServiceResolvedEvent(service: service),
          );
        }
      });
    }
    platform.notify();
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    platform.record('stop:$index');
    final gate = stopGate;
    if (gate != null) await gate.future;
    if (failStop) {
      platform.notify();
      throw StateError('native stop failed');
    }
    if (!_stopped) {
      _stopped = true;
      if (_started) {
        platform.active--;
      }
    }
    if (!_controller.isClosed) await _controller.close();
    stopFinished = true;
    platform.notify();
  }
}

class _DiscoveryResultRecorder {
  _DiscoveryResultRecorder(PluginManager manager) {
    _subscription = manager.emitStream.listen((event) {
      if (event['event'] != 'result') return;
      final payload = event['payload'];
      results.add(payload is String ? jsonDecode(payload) : payload);
      _completeWaiters();
    });
  }

  final List<Object?> results = [];
  final List<({int count, Completer<void> completer})> _waiters = [];
  late final StreamSubscription<Map<String, dynamic>> _subscription;

  void _completeWaiters() {
    for (final waiter in _waiters.toList()) {
      if (results.length >= waiter.count) {
        _waiters.remove(waiter);
        waiter.completer.complete();
      }
    }
  }

  Future<Object?> waitFor(int count) {
    if (results.length >= count) return Future.value(results[count - 1]);
    final waiter = (count: count, completer: Completer<void>());
    _waiters.add(waiter);
    return waiter.completer.future.then((_) => results[count - 1]);
  }

  Future<void> cancel() => _subscription.cancel();
}

class _FakeBonsoirPlatform extends BonsoirPlatformInterface {
  final List<_FakeBonsoirAction> actions = [];
  final List<String> events = [];
  final List<({bool Function() predicate, Completer<void> completer})>
  _waiters = [];
  bool hangInitializeFirst = false;
  bool hangStartFirst = false;
  BonsoirService? serviceOnStart;
  int active = 0;
  int maxActive = 0;

  void record(String event) {
    events.add(event);
    notify();
  }

  void notify() {
    for (final waiter in _waiters.toList()) {
      if (waiter.completer.isCompleted) {
        _waiters.remove(waiter);
        continue;
      }
      if (waiter.predicate()) {
        _waiters.remove(waiter);
        waiter.completer.complete();
      }
    }
  }

  Future<void> waitFor(bool Function() predicate) {
    if (predicate()) return Future.value();
    final waiter = (predicate: predicate, completer: Completer<void>());
    _waiters.add(waiter);
    return waiter.completer.future;
  }

  @override
  BonsoirAction<BonsoirDiscoveryEvent> createDiscoveryAction(
    String type, {
    bool printLogs = false,
  }) {
    final action = _FakeBonsoirAction(
      index: actions.length,
      platform: this,
      type: type,
    );
    actions.add(action);
    record('create:${action.index}');
    return action;
  }

  @override
  BonsoirAction<BonsoirBroadcastEvent> createBroadcastAction(
    BonsoirService service, {
    bool printLogs = false,
  }) => throw UnimplementedError();
}

const _grinder = PluginMdnsService(
  name: 'Mahlkoenig grinder E64 WS (HSG) family (hemrohsg3B2D6C)',
  host: 'hemrohsg3B2D6C.local',
  port: 443,
  addresses: ['192.168.200.103', 'fe80::1'],
  txt: {'grindername': 'HemroHsg-3B2D6C', 'serialno': '3B2D6C'},
);
const _printer = PluginMdnsService(
  name: 'Office printer',
  host: 'printer.local',
  port: 443,
);

Map<String, dynamic> _manifestJson({
  Object? discovery = const {
    'mdns': [
      {'type': '_https._tcp', 'namePrefix': 'Mahlkoenig grinder'},
    ],
  },
  List<String> permissions = const ['emit', 'network.discovery'],
}) => {
  'id': 'e64.discovery',
  'name': 'E64',
  'author': 'Test',
  'description': 'Test',
  'version': '1.0.0',
  'apiVersion': 1,
  'permissions': permissions,
  'settings': <String, dynamic>{},
  'api': <Object>[],
  'discovery': ?discovery,
};

void main() {
  group('manifest discovery', () {
    test('parses declared mdns service types', () {
      final manifest = PluginManifest.fromJson(_manifestJson());
      expect(manifest.mdnsDiscovery.single.serviceType, '_https._tcp');
      expect(manifest.mdnsDiscovery.single.namePrefix, 'Mahlkoenig grinder');
      expect(
        PluginManifest.fromJson(_manifestJson(discovery: null)).mdnsDiscovery,
        isEmpty,
      );
      expect(
        PluginManifest.fromJson(_manifestJson(discovery: {'ssdp': <Object>[]}))
            .mdnsDiscovery,
        isEmpty,
        reason: 'unknown discovery kinds are left for future hosts',
      );
    });

    for (final invalid in <Object>[
      'mdns',
      {'mdns': null},
      {'mdns': <Object>[]},
      {
        'mdns': [
          {'type': 'https', 'namePrefix': 'x'},
        ],
      },
      {
        'mdns': [
          {'type': '_https._tcp', 'namePrefix': ' '},
        ],
      },
      {
        'mdns': [
          {'type': '_https._tcp'},
        ],
      },
      {
        'mdns': [
          {'type': '_https._tcp', 'namePrefix': 'x', 'extra': true},
        ],
      },
    ]) {
      test('rejects $invalid', () {
        expect(
          () => PluginManifest.fromJson(_manifestJson(discovery: invalid)),
          throwsFormatException,
        );
      });
    }
  });

  group('browse request', () {
    const declared = [
      PluginMdnsDeclaration(
        serviceType: '_https._tcp',
        namePrefix: 'Mahlkoenig grinder',
      ),
    ];

    test('defaults to the declared prefix and clamps the timeout', () {
      final request = resolvePluginDiscoveryRequest(declared, {
        'serviceType': '_https._tcp',
        'timeoutMs': 60000,
      });
      expect(request.namePrefixes, ['Mahlkoenig grinder']);
      expect(request.timeout, maxPluginDiscoveryTimeout);
      expect(
        resolvePluginDiscoveryRequest(declared, {
          'serviceType': '_https._tcp',
        }).timeout,
        defaultPluginDiscoveryTimeout,
      );
    });

    test('a narrower prefix is allowed, a different one is not', () {
      expect(
        resolvePluginDiscoveryRequest(declared, {
          'serviceType': '_https._tcp',
          'namePrefix': 'mahlkoenig grinder E64',
        }).namePrefixes,
        ['mahlkoenig grinder E64'],
      );
      for (final options in [
        {'serviceType': '_https._tcp', 'namePrefix': 'Office'},
        {'serviceType': '_https._tcp', 'namePrefix': '   '},
        {'serviceType': '_ipp._tcp'},
        {'serviceType': '_https._tcp', 'timeoutMs': 'soon'},
        {'serviceType': '_https._tcp', 'timeoutMs': double.nan},
        'not an object',
      ]) {
        expect(
          () => resolvePluginDiscoveryRequest(declared, options),
          throwsFormatException,
          reason: '$options',
        );
      }
    });

    test(
      'matches service types case-insensitively and returns canonical type',
      () {
        final request = resolvePluginDiscoveryRequest(declared, {
          'serviceType': '_HTTPS._TCP',
        });
        expect(request.serviceType, '_https._tcp');
        expect(request.namePrefixes, ['Mahlkoenig grinder']);
      },
    );
  });

  test('bonsoir services map IPv4 first, without the trailing dot', () {
    final service = PluginMdnsService.fromBonsoir(
      BonsoirService(
        name: 'Mahlkoenig grinder E64',
        type: '_https._tcp',
        port: 443,
        hostname: 'hemrohsg3B2D6C.local.',
        hostAddresses: const ['fe80::1', '192.168.200.103'],
        attributes: const {'serialno': '3B2D6C'},
      ),
    );
    expect(service.toJson(), {
      'name': 'Mahlkoenig grinder E64',
      'host': 'hemrohsg3B2D6C.local',
      'port': 443,
      'addresses': ['192.168.200.103', 'fe80::1'],
      'txt': {'serialno': '3B2D6C'},
    });

    final invalidAddress = PluginMdnsService.fromBonsoir(
      BonsoirService(
        name: 'Other grinder',
        type: '_https._tcp',
        port: 443,
        hostname: '.',
        hostAddresses: const ['999.1.1.1', 'fe80::1', '192.168.1.5'],
      ),
    );
    expect(invalidAddress.addresses, ['192.168.1.5', 'fe80::1']);
    expect(invalidAddress.host, '192.168.1.5');
  });

  group('host.discovery.browse', () {
    late PluginManager manager;
    late List<({String type, Duration timeout})> browses;
    late Completer<void> release;
    late Completer<void> firstStarted;

    setUp(() {
      browses = [];
      release = Completer<void>()..complete();
      firstStarted = Completer<void>();
      manager = PluginManager(
        kvStore: FakeKeyValueStoreService(),
        mdnsBrowser: (type, timeout, accepts) async {
          browses.add((type: type, timeout: timeout));
          if (!firstStarted.isCompleted) firstStarted.complete();
          await release.future;
          expect(accepts(_grinder.name), isTrue);
          expect(accepts(_printer.name), isFalse);
          return const [_printer, _grinder];
        },
      );
    });
    tearDown(() => manager.dispose());

    Future<Object?> run(String js, {Map<String, dynamic>? manifest}) async {
      final result = Completer<Object?>();
      final sub = manager.emitStream.listen((event) {
        if (!result.isCompleted) result.complete(event['payload']);
      });
      addTearDown(sub.cancel);
      await manager.loadPlugin(
        id: 'e64.discovery',
        manifest: PluginManifest.fromJson(manifest ?? _manifestJson()),
        settings: {},
        jsCode:
            '''
          function createPlugin(host) {
            const report = (value) => host.emit("result", JSON.stringify(value));
            const fail = (e) => report({ error: e.message, code: e.code });
            return { id: "e64.discovery", onLoad() { $js } };
          }
        ''',
      );
      return jsonDecode(
        await result.future.timeout(const Duration(seconds: 5)) as String,
      );
    }

    test('returns only declared, matching services', () async {
      final result = await run(
        'host.discovery.browse({ serviceType: "_https._tcp", '
        'namePrefix: "Mahlkoenig grinder", timeoutMs: 1500 })'
        '.then(report, fail);',
      );

      expect(result, [_grinder.toJson()]);
      expect(browses.single.type, '_https._tcp');
      expect(browses.single.timeout, const Duration(milliseconds: 1500));
    });

    test('an undeclared service type is refused without browsing', () async {
      final result = await run(
        'host.discovery.browse({ serviceType: "_ipp._tcp" }).then(report, fail);',
      );

      expect(result, containsPair('code', 'validation'));
      expect(browses, isEmpty);
    });

    test('a plugin without network.discovery is refused', () async {
      final result = await run(
        'host.discovery.browse({ serviceType: "_https._tcp" }).then(report, fail);',
        manifest: _manifestJson(
          permissions: const [
            'emit',
            'api',
            'network.websocket',
            'network.tcp',
            'network.tls',
          ],
        ),
      );

      expect(result, containsPair('code', 'permission'));
      expect(browses, isEmpty);
    });

    test('accepts the type alias and network.discovery permission', () async {
      final result = await run(
        'host.discovery.browse({ type: "_https._tcp" }).then(report, fail);',
        manifest: _manifestJson(
          permissions: const ['emit', 'network.discovery'],
        ),
      );

      expect(result, [_grinder.toJson()]);
    });

    test('one browse runs at a time per plugin', () async {
      release = Completer<void>();
      final firstDone = manager.emitStream.firstWhere(
        (event) => event['event'] == 'firstDone',
      );
      final result = run('''
        const options = { serviceType: "_https._tcp" };
        const first = host.discovery.browse(options);
        first.then(
          (services) => host.emit("firstDone", services.length),
          () => {}
        );
        host.discovery.browse(options).then(
          () => report({ second: "resolved" }),
          (e) => report({ code: e.code })
        );
      ''');
      await firstStarted.future;
      expect(await result, {'code': 'busy'});
      release.complete();
      expect(
        (await firstDone.timeout(const Duration(seconds: 5)))['payload'],
        1,
      );
      expect(browses, hasLength(1));
    });
  });

  group('host.discovery lifecycle with fake Bonsoir', () {
    late BonsoirPlatformInterface originalPlatform;
    late _FakeBonsoirPlatform platform;
    late PluginManager manager;

    const browseJs = '''
      function createPlugin(host) {
        return {
          id: "e64.discovery",
          onLoad() {
            host.discovery.browse({
              serviceType: "_https._tcp",
              timeoutMs: 10000
            }).then(() => {}, () => {});
          },
          onEvent(event) {
            if (event.name === "again") {
              host.discovery.browse({
                serviceType: "_https._tcp",
                timeoutMs: 250
              }).then(
                (services) => host.emit("result", JSON.stringify(services)),
                (e) => host.emit("result", JSON.stringify({error: e.message, code: e.code}))
              );
            }
          }
        };
      }
    ''';

    const reportBrowseJs = '''
      function createPlugin(host) {
        const report = (value) => host.emit("result", JSON.stringify(value));
        const fail = (e) => report({error: e.message, code: e.code});
        return {
          id: "e64.discovery",
          onLoad() {
            host.discovery.browse({
              serviceType: "_https._tcp",
              timeoutMs: 250
            }).then(report, fail);
          },
          onEvent(event) {
            if (event.name === "again") {
              host.discovery.browse({
                serviceType: "_https._tcp",
                timeoutMs: 250
              }).then(report, fail);
            }
          }
        };
      }
    ''';

    Future<void> load(String jsCode) => manager.loadPlugin(
      id: 'e64.discovery',
      manifest: PluginManifest.fromJson(_manifestJson()),
      settings: const {},
      jsCode: jsCode,
    );

    setUp(() {
      originalPlatform = BonsoirPlatformInterface.instance;
      platform = _FakeBonsoirPlatform();
      BonsoirPlatformInterface.instance = platform;
      manager = PluginManager(kvStore: FakeKeyValueStoreService());
    });

    tearDown(() async {
      await manager.dispose();
      BonsoirPlatformInterface.instance = originalPlatform;
    });

    test('unload promptly stops Bonsoir and reload does not overlap', () async {
      await load(browseJs);
      await platform.waitFor(() => platform.actions.length == 1);
      await platform.waitFor(() => platform.actions.single.startCalls == 1);
      expect(platform.active, 1);
      expect(platform.maxActive, 1);

      final unloadWatch = Stopwatch()..start();
      await manager.unloadPlugin('e64.discovery');
      unloadWatch.stop();

      expect(platform.actions.single.stopCalls, 1);
      expect(platform.actions.single.isStopped, isTrue);
      expect(platform.active, 0);
      expect(
        unloadWatch.elapsed,
        lessThan(const Duration(seconds: 1)),
        reason:
            'unload should cancel the browse instead of waiting for timeout',
      );

      await load(browseJs);
      await platform.waitFor(() => platform.actions.length == 2);
      await platform.waitFor(() => platform.actions[1].startCalls == 1);

      expect(platform.actions[0].isStopped, isTrue);
      expect(platform.actions[1].isStopped, isFalse);
      expect(platform.maxActive, 1);
      expect(platform.active, 1);

      await manager.unloadPlugin('e64.discovery');
      expect(platform.actions[1].isStopped, isTrue);
      expect(platform.active, 0);
    });

    for (final phase in ['initialize', 'start']) {
      test('hung $phase times out, cleans up and allows retry', () async {
        platform.hangInitializeFirst = phase == 'initialize';
        platform.hangStartFirst = phase == 'start';
        platform.serviceOnStart = BonsoirService(
          name: 'Mahlkoenig grinder E64',
          type: '_https._tcp',
          port: 443,
          hostname: 'host.local',
          hostAddresses: const ['192.168.1.5'],
          attributes: const {'serialno': '3B2D6C'},
        );
        final results = <Object?>[];
        final resultWaiters = <({int count, Completer<void> completer})>[];
        void completeResultWaiters() {
          for (final waiter in resultWaiters.toList()) {
            if (results.length >= waiter.count) {
              resultWaiters.remove(waiter);
              waiter.completer.complete();
            }
          }
        }

        Future<void> waitForResults(int count) {
          if (results.length >= count) return Future.value();
          final waiter = (count: count, completer: Completer<void>());
          resultWaiters.add(waiter);
          return waiter.completer.future;
        }

        final subscription = manager.emitStream.listen((event) {
          if (event['event'] == 'result') {
            results.add(event['payload']);
            completeResultWaiters();
          }
        });
        addTearDown(subscription.cancel);

        await load(reportBrowseJs);
        await waitForResults(1);
        final first = jsonDecode(results.first as String) as Map;
        expect(first['error'], 'Discovery timed out');
        expect(first['code'], isNull);
        expect(platform.actions, hasLength(1));
        expect(platform.actions.single.stopCalls, 1);
        expect(platform.actions.single.isStopped, isTrue);
        expect(platform.active, 0);
        expect(manager.activePendingOperationCount, 0);

        manager.dispatchEvent('e64.discovery', 'again', const {});
        await waitForResults(2);
        final second = jsonDecode(results[1] as String) as List;
        expect(second.single, containsPair('name', 'Mahlkoenig grinder E64'));
        expect(platform.actions, hasLength(2));
        expect(platform.actions[0].isStopped, isTrue);
        expect(platform.actions[1].stopCalls, 1);
        expect(platform.active, 0);
      });
    }

    test(
      'delayed native stop holds unload until shutdown is confirmed',
      () async {
        await load(browseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final action = platform.actions.single;
        await platform.waitFor(() => action.startCalls == 1);
        final gate = Completer<void>();
        action.stopGate = gate;
        var unloaded = false;
        final unload = manager.unloadPlugin('e64.discovery').then((_) {
          unloaded = true;
        });

        await platform.waitFor(() => action.stopCalls == 1);
        expect(unloaded, isFalse);
        expect(action.isStopped, isFalse);
        expect(platform.active, 1);

        gate.complete();
        await unload;
        expect(unloaded, isTrue);
        expect(action.stopCalls, 1);
        expect(action.isStopped, isTrue);
        expect(platform.active, 0);
      },
    );

    test(
      'failed native stop keeps browse blocked until shutdown is confirmed',
      () async {
        await load(browseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final first = platform.actions.single;
        await platform.waitFor(() => first.startCalls == 1);
        first.failStop = true;
        await expectLater(
          manager.unloadPlugin('e64.discovery'),
          throwsA(isA<StateError>()),
        );
        expect(first.stopCalls, 2);
        expect(first.isStopped, isFalse);
        expect(platform.active, 1);

        await load(browseJs);
        final blockedResult = Completer<Map<String, dynamic>>();
        final subscription = manager.emitStream.listen((event) {
          if (event['event'] == 'result' && !blockedResult.isCompleted) {
            blockedResult.complete(
              jsonDecode(event['payload'] as String) as Map<String, dynamic>,
            );
          }
        });
        addTearDown(subscription.cancel);

        manager.dispatchEvent('e64.discovery', 'again', const {});
        final blocked = await blockedResult.future.timeout(
          const Duration(seconds: 5),
        );
        expect(blocked['code'], 'busy');
        expect(platform.actions, hasLength(1));
        expect(platform.maxActive, 1);

        first.failStop = false;
        manager.dispatchEvent('e64.discovery', 'again', const {});
        await platform.waitFor(() => platform.actions.length == 2);
        await platform.waitFor(() => platform.actions[1].startCalls == 1);
        expect(first.isStopped, isTrue);
        expect(first.stopCalls, greaterThan(1));
        expect(platform.actions[1].isStopped, isFalse);
        expect(platform.active, 1);
        expect(platform.maxActive, 1);

        await manager.unloadPlugin('e64.discovery');
        expect(platform.actions[1].isStopped, isTrue);
        expect(platform.active, 0);
      },
    );

    test(
      'stop confirmed after timeout releases stale browse and recovers reload',
      () async {
        await load(browseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final first = platform.actions.single;
        await platform.waitFor(() => first.startCalls == 1);
        final gate = Completer<void>();
        first.stopGate = gate;

        await expectLater(
          manager.unloadPlugin('e64.discovery'),
          throwsA(isA<TimeoutException>()),
        );
        expect(first.stopCalls, 1);
        expect(first.isStopped, isFalse);
        expect(platform.active, 1);
        expect(manager.activeDiscoveryCount, 1);

        final recorder = _DiscoveryResultRecorder(manager);
        addTearDown(recorder.cancel);
        await load(reportBrowseJs);
        final blocked = await recorder.waitFor(1) as Map<String, dynamic>;
        expect(blocked['code'], 'busy');
        manager.dispatchEvent('e64.discovery', 'again', const {});
        final stillBlocked = await recorder.waitFor(2) as Map<String, dynamic>;
        expect(stillBlocked['code'], 'busy');
        expect(platform.actions, hasLength(1));
        expect(platform.maxActive, 1);

        gate.complete();
        await platform.waitFor(() => first.stopFinished);
        await Future<void>.microtask(() {});
        expect(first.isStopped, isTrue);
        expect(platform.active, 0);

        manager.dispatchEvent('e64.discovery', 'again', const {});
        await platform.waitFor(() => platform.actions.length == 2);
        await platform.waitFor(() => platform.actions[1].startCalls == 1);
        expect(first.isStopped, isTrue);
        expect(platform.actions[1].isStopped, isFalse);
        expect(platform.active, 1);
        expect(platform.maxActive, 1);
        expect(manager.activeDiscoveryCount, 1);

        await manager.unloadPlugin('e64.discovery');
        expect(platform.actions[1].isStopped, isTrue);
        expect(platform.active, 0);
        expect(manager.activeDiscoveryCount, 0);
      },
    );

    test(
      'normal completion stop failure retries on next browse without overlap',
      () async {
        final recorder = _DiscoveryResultRecorder(manager);
        addTearDown(recorder.cancel);
        await load(reportBrowseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final first = platform.actions.single;
        await platform.waitFor(() => first.startCalls == 1);
        first.failStop = true;

        final firstResult = await recorder.waitFor(1) as Map<String, dynamic>;
        expect(firstResult['error'], 'Discovery shutdown was not confirmed');
        expect(first.stopCalls, 1);
        expect(first.isStopped, isFalse);
        expect(platform.active, 1);
        expect(manager.activeDiscoveryCount, 1);

        manager.dispatchEvent('e64.discovery', 'again', const {});
        final blocked = await recorder.waitFor(2) as Map<String, dynamic>;
        expect(blocked['code'], 'busy');
        expect(first.stopCalls, 2);
        expect(platform.actions, hasLength(1));
        expect(platform.maxActive, 1);
        expect(manager.activeDiscoveryCount, 1);

        first.failStop = false;
        manager.dispatchEvent('e64.discovery', 'again', const {});
        await platform.waitFor(() => platform.actions.length == 2);
        await platform.waitFor(() => platform.actions[1].startCalls == 1);
        expect(first.isStopped, isTrue);
        expect(platform.actions[1].isStopped, isFalse);
        expect(platform.active, 1);
        expect(platform.maxActive, 1);
        expect(manager.activeDiscoveryCount, 1);

        await manager.unloadPlugin('e64.discovery');
        expect(platform.actions[1].isStopped, isTrue);
        expect(platform.active, 0);
        expect(manager.activeDiscoveryCount, 0);
      },
    );

    test(
      'timeout failure stop failure retries on next browse until confirmed',
      () async {
        platform.hangStartFirst = true;
        final recorder = _DiscoveryResultRecorder(manager);
        addTearDown(recorder.cancel);
        await load(reportBrowseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final first = platform.actions.single;
        await platform.waitFor(() => first.startCalls == 1);
        first.failStop = true;

        final firstResult = await recorder.waitFor(1) as Map<String, dynamic>;
        expect(firstResult['error'], 'Discovery timed out');
        expect(first.stopCalls, 2);
        expect(first.isStopped, isFalse);
        expect(manager.activeDiscoveryCount, 1);

        manager.dispatchEvent('e64.discovery', 'again', const {});
        final blocked = await recorder.waitFor(2) as Map<String, dynamic>;
        expect(blocked['code'], 'busy');
        expect(first.stopCalls, 3);
        expect(platform.actions, hasLength(1));

        first.failStop = false;
        manager.dispatchEvent('e64.discovery', 'again', const {});
        await platform.waitFor(() => platform.actions.length == 2);
        await platform.waitFor(() => platform.actions[1].startCalls == 1);
        expect(first.isStopped, isTrue);
        expect(platform.actions[1].isStopped, isFalse);
        expect(platform.active, 1);
        expect(platform.maxActive, 1);
        expect(manager.activeDiscoveryCount, 1);

        await manager.unloadPlugin('e64.discovery');
        expect(platform.actions[1].isStopped, isTrue);
        expect(platform.active, 0);
        expect(manager.activeDiscoveryCount, 0);
      },
    );

    test(
      'cancelAllOperations retains unresolved discovery shutdown protection',
      () async {
        await load(browseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final first = platform.actions.single;
        await platform.waitFor(() => first.startCalls == 1);
        first.failStop = true;

        await manager.cancelAllOperations();
        expect(manager.activeDiscoveryCount, 1);
        expect(first.isStopped, isFalse);
        expect(platform.active, 1);
        expect(first.stopCalls, 2);

        final recorder = _DiscoveryResultRecorder(manager);
        addTearDown(recorder.cancel);
        manager.dispatchEvent('e64.discovery', 'again', const {});
        final blocked = await recorder.waitFor(1) as Map<String, dynamic>;
        expect(blocked['code'], 'busy');
        expect(platform.actions, hasLength(1));
        expect(platform.maxActive, 1);
        expect(manager.activeDiscoveryCount, 1);

        first.failStop = false;
        manager.dispatchEvent('e64.discovery', 'again', const {});
        await platform.waitFor(() => platform.actions.length == 2);
        await platform.waitFor(() => platform.actions[1].startCalls == 1);
        expect(first.isStopped, isTrue);
        expect(platform.active, 1);
        expect(platform.maxActive, 1);
        expect(manager.activeDiscoveryCount, 1);

        await manager.unloadPlugin('e64.discovery');
        expect(platform.actions[1].isStopped, isTrue);
        expect(platform.active, 0);
        expect(manager.activeDiscoveryCount, 0);
      },
    );

    test(
      'unload while retry waits for delayed stop does not start a browse',
      () async {
        final recorder = _DiscoveryResultRecorder(manager);
        addTearDown(recorder.cancel);
        await load(reportBrowseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final first = platform.actions.single;
        await platform.waitFor(() => first.startCalls == 1);
        first.failStop = true;
        final firstResult = await recorder.waitFor(1) as Map<String, dynamic>;
        expect(firstResult['error'], 'Discovery shutdown was not confirmed');

        first.failStop = false;
        final gate = Completer<void>();
        first.stopGate = gate;
        manager.dispatchEvent('e64.discovery', 'again', const {});
        await platform.waitFor(() => first.stopCalls == 2);

        await expectLater(
          manager.unloadPlugin('e64.discovery'),
          throwsA(isA<TimeoutException>()),
        );
        gate.complete();
        await platform.waitFor(() => first.stopFinished);
        await pumpEventQueue();

        expect(first.isStopped, isTrue);
        expect(platform.actions, hasLength(1));
        expect(platform.active, 0);
        expect(manager.activeDiscoveryCount, 0);
      },
    );

    test('cancelAllOperations while retry waits for delayed stop does not start a browse', () async {
      final recorder = _DiscoveryResultRecorder(manager);
      addTearDown(recorder.cancel);
      await load(reportBrowseJs);
      await platform.waitFor(() => platform.actions.length == 1);
      final first = platform.actions.single;
      await platform.waitFor(() => first.startCalls == 1);
      first.failStop = true;
      final firstResult = await recorder.waitFor(1) as Map<String, dynamic>;
      expect(firstResult['error'], 'Discovery shutdown was not confirmed');

      first.failStop = false;
      final gate = Completer<void>();
      first.stopGate = gate;
      manager.dispatchEvent('e64.discovery', 'again', const {});
      await platform.waitFor(() => first.stopCalls == 2);

      await manager.cancelAllOperations();
      gate.complete();
      await platform.waitFor(() => first.stopFinished);
      await pumpEventQueue();

      expect(first.isStopped, isTrue);
      expect(platform.actions, hasLength(1));
      expect(platform.active, 0);
      expect(manager.activeDiscoveryCount, 0);
    });
  });

  group('native Bonsoir session lifecycle', () {
    late BonsoirPlatformInterface originalPlatform;
    late _FakeBonsoirPlatform platform;

    setUp(() {
      originalPlatform = BonsoirPlatformInterface.instance;
      platform = _FakeBonsoirPlatform();
      BonsoirPlatformInterface.instance = platform;
    });

    tearDown(() {
      BonsoirPlatformInterface.instance = originalPlatform;
    });

    test(
      'stop pending past timeout stays unresolved until later confirmation',
      () {
        fakeAsync((async) {
          final session = startBonsoirMdnsBrowse(
            '_https._tcp',
            const Duration(seconds: 10),
            (_) => true,
          );
          unawaited(
            session.result.then<void>(
              (_) {},
              onError: (Object _, StackTrace _) {},
            ),
          );
          async.flushMicrotasks();
          final action = platform.actions.single;
          expect(action.startCalls, 1);
          final gate = Completer<void>();
          action.stopGate = gate;

          Object? cancelError;
          var cancelDone = false;
          unawaited(
            session.cancel().then<void>(
              (_) {
                cancelDone = true;
              },
              onError: (Object error, StackTrace _) {
                cancelDone = true;
                cancelError = error;
              },
            ),
          );
          async.flushMicrotasks();
          expect(action.stopCalls, 1);
          expect(cancelDone, isFalse);

          async.elapse(pluginDiscoveryStopTimeout);
          async.flushMicrotasks();
          expect(cancelDone, isTrue);
          expect(cancelError, isA<TimeoutException>());
          expect(session.shutdownConfirmed, isFalse);

          Object? retryError;
          var retryDone = false;
          unawaited(
            session.cancel().then<void>(
              (_) {
                retryDone = true;
              },
              onError: (Object error, StackTrace _) {
                retryDone = true;
                retryError = error;
              },
            ),
          );
          async.flushMicrotasks();
          expect(retryDone, isTrue);
          expect(retryError, isA<TimeoutException>());
          expect(action.stopCalls, 1);

          gate.complete();
          async.flushMicrotasks();
          expect(session.shutdownConfirmed, isTrue);
          var retrySucceeded = false;
          unawaited(
            session.cancel().then<void>((_) {
              retrySucceeded = true;
            }),
          );
          async.flushMicrotasks();
          expect(retrySucceeded, isTrue);
          expect(action.stopCalls, 1);
        });
      },
    );

    test('bounds in-flight resolutions and retained results', () {
      fakeAsync((async) {
        final session = startBonsoirMdnsBrowse(
          '_https._tcp',
          const Duration(seconds: 1),
          (name) => name.startsWith('Mahlkoenig grinder'),
        );
        List<PluginMdnsService>? result;
        Object? error;
        unawaited(
          session.result.then<void>(
            (services) {
              result = services;
            },
            onError: (Object e, StackTrace _) {
              error = e;
            },
          ),
        );
        async.flushMicrotasks();
        final action = platform.actions.single;
        expect(action.startCalls, 1);

        for (var i = 0; i < 100; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);
        expect(
          action.maxInFlightResolves,
          maxInFlightPluginDiscoveryResolutions,
        );

        while (action.resolveCalls < maxPluginDiscoveryResults) {
          final before = action.resolveCalls;
          action.completePendingResolves();
          async.flushMicrotasks();
          expect(action.resolveCalls, greaterThan(before));
          expect(
            action.resolveCalls,
            lessThanOrEqualTo(maxPluginDiscoveryResults),
          );
        }
        action.completePendingResolves();
        async.flushMicrotasks();
        expect(action.resolveCalls, maxPluginDiscoveryResults);
        expect(
          action.maxInFlightResolves,
          lessThanOrEqualTo(maxInFlightPluginDiscoveryResolutions),
        );
        // Completed resolutions without a retained result release their slots.
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder extra',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, maxPluginDiscoveryResults + 1);
        action.completePendingResolves();
        async.flushMicrotasks();

        for (var i = 0; i < 100; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder resolved $i',
                type: '_https._tcp',
                port: 443,
                hostname: 'host$i.local',
                hostAddresses: ['192.168.1.${i + 1}'],
              ),
            ),
          );
        }
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
        expect(result, hasLength(maxPluginDiscoveryResults));
      });
    });

    test('resolution failures release capacity for later services', () {
      fakeAsync((async) {
        final session = startBonsoirMdnsBrowse(
          '_https._tcp',
          const Duration(seconds: 1),
          (name) => name.startsWith('Mahlkoenig grinder'),
        );
        List<PluginMdnsService>? result;
        Object? error;
        unawaited(
          session.result.then<void>(
            (services) {
              result = services;
            },
            onError: (Object e, StackTrace _) {
              error = e;
            },
          ),
        );
        async.flushMicrotasks();
        final action = platform.actions.single;
        expect(action.startCalls, 1);

        for (var i = 0; i < 100; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder failed $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);
        while (action.resolveCalls < maxPluginDiscoveryResults) {
          final before = action.resolveCalls;
          action.completePendingResolves(fail: true);
          async.flushMicrotasks();
          expect(action.resolveCalls, greaterThan(before));
        }
        action.completePendingResolves(fail: true);
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder later',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, maxPluginDiscoveryResults + 1);
        action.completePendingResolves();
        async.flushMicrotasks();
        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder later',
              type: '_https._tcp',
              port: 443,
              hostname: 'later.local',
              hostAddresses: const ['192.168.1.20'],
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
        expect(result!.single.name, 'Mahlkoenig grinder later');
      });
    });

    test('service loss releases retained and queued capacity', () {
      fakeAsync((async) {
        final session = startBonsoirMdnsBrowse(
          '_https._tcp',
          const Duration(seconds: 1),
          (name) => name.startsWith('Mahlkoenig grinder'),
        );
        List<PluginMdnsService>? result;
        Object? error;
        unawaited(
          session.result.then<void>(
            (services) {
              result = services;
            },
            onError: (Object e, StackTrace _) {
              error = e;
            },
          ),
        );
        async.flushMicrotasks();
        final action = platform.actions.single;
        expect(action.startCalls, 1);

        for (var i = 0; i < maxPluginDiscoveryResults; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder retained $i',
                type: '_https._tcp',
                port: 443,
                hostname: 'host$i.local',
                hostAddresses: ['192.168.2.${i + 1}'],
              ),
            ),
          );
        }
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder blocked',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        expect(action.resolveCalls, 0);

        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder retained 0',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder later',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, 1);
        action.completePendingResolves();
        async.flushMicrotasks();
        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder later',
              type: '_https._tcp',
              port: 443,
              hostname: 'later.local',
              hostAddresses: const ['192.168.2.200'],
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
        expect(result, hasLength(maxPluginDiscoveryResults));
        expect(
          result!.map((service) => service.name),
          contains('Mahlkoenig grinder later'),
        );
        expect(
          result!.map((service) => service.name),
          isNot(contains('Mahlkoenig grinder retained 0')),
        );
      });
    });

    test('queued service loss releases resolution capacity', () {
      fakeAsync((async) {
        final session = startBonsoirMdnsBrowse(
          '_https._tcp',
          const Duration(seconds: 1),
          (name) => name.startsWith('Mahlkoenig grinder'),
        );
        unawaited(
          session.result.then<void>(
            (_) {},
            onError: (Object _, StackTrace _) {},
          ),
        );
        async.flushMicrotasks();
        final action = platform.actions.single;

        for (var i = 0; i < maxPluginDiscoveryResults; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder queued $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder queued 8',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder replacement',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolvedNames,
          isNot(contains('Mahlkoenig grinder queued 8')),
        );
        var rounds = 0;
        while (!action.resolvedNames.contains(
              'Mahlkoenig grinder replacement',
            ) &&
            rounds < maxPluginDiscoveryResults + 1) {
          action.completePendingResolves();
          async.flushMicrotasks();
          rounds++;
        }
        action.completePendingResolves();
        async.flushMicrotasks();
        expect(
          action.resolvedNames,
          contains('Mahlkoenig grinder replacement'),
        );
        expect(
          action.resolvedNames,
          isNot(contains('Mahlkoenig grinder queued 8')),
        );
        expect(action.resolveCalls, maxPluginDiscoveryResults);
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
      });
    });
  });
}
