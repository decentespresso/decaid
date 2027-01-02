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

PluginMdnsBrowseSession _startBonsoirSession(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
) => startBonsoirMdnsBrowse(
  serviceType,
  timeout,
  accepts,
  stopAckConfirmsAfterTimeout: false,
);

PluginMdnsBrowseSession _startDarwinBonsoirSession(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
) => startBonsoirMdnsBrowse(
  serviceType,
  timeout,
  accepts,
  stopAckConfirmsAfterTimeout: true,
);

PluginMdnsBrowseSession _startFastDarwinBonsoirSession(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
) => startBonsoirMdnsBrowse(
  serviceType,
  timeout,
  accepts,
  stopAckConfirmsAfterTimeout: true,
  stopTimeout: const Duration(milliseconds: 50),
);

class _PendingFakeResolve {
  _PendingFakeResolve(this.name);

  final String name;
  final Completer<void> completer = Completer<void>();
}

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
  final List<_PendingFakeResolve> _pendingResolves = [];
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
  bool rejectStop = false;
  bool suppressStopOutcome = false;
  bool acknowledgeStopWithoutEvent = false;
  bool delayAckAtStopGate = false;
  bool stopFinished = false;
  Completer<void>? stopGate;

  bool get hasEventSubscription => _controller.hasListener;

  void emitEvent(BonsoirDiscoveryEvent event) {
    if (!_controller.isClosed) _controller.add(event);
  }

  void emitError(Object error, {bool close = false}) {
    if (_controller.isClosed) return;
    _controller.addError(error);
    if (close) unawaited(_controller.close());
  }

  void closeEventStream() {
    if (!_controller.isClosed) unawaited(_controller.close());
  }

  void acknowledgePendingResolves({bool fail = false}) {
    final pending = _pendingResolves.toList();
    _pendingResolves.clear();
    for (final resolve in pending) {
      if (resolve.completer.isCompleted) continue;
      if (fail) {
        resolve.completer.completeError(StateError('resolve failed'));
      } else {
        resolve.completer.complete();
      }
    }
  }

  void acknowledgeNamedResolve(String name, {bool fail = false}) {
    for (final resolve in _pendingResolves) {
      if (resolve.name != name || resolve.completer.isCompleted) continue;
      _pendingResolves.remove(resolve);
      if (fail) {
        resolve.completer.completeError(StateError('resolve failed'));
      } else {
        resolve.completer.complete();
      }
      return;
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
    final resolve = _PendingFakeResolve(service.name);
    _pendingResolves.add(resolve);
    return resolve.completer.future.whenComplete(() {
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
    if (rejectStop) {
      throw StateError('stop rejected');
    }
    if (delayAckAtStopGate) {
      final gate = stopGate;
      if (gate != null) await gate.future;
    }
    if (acknowledgeStopWithoutEvent) {
      _stopped = true;
      if (_started) platform.active--;
      platform.notify();
      return;
    }
    // Android acknowledges stop() before the native stopped/failure callback.
    unawaited(Future<void>.microtask(_finishStop));
  }

  Future<void> _finishStop() async {
    final gate = stopGate;
    if (gate != null) await gate.future;
    if (suppressStopOutcome) {
      platform.notify();
      return;
    }
    if (failStop) {
      if (!_controller.isClosed) {
        _controller.addError(StateError('native stop failed'));
      }
      platform.notify();
      return;
    }
    if (!_stopped) {
      _stopped = true;
      if (_started) platform.active--;
    }
    if (!_controller.isClosed) {
      _controller.add(const BonsoirDiscoveryStoppedEvent());
      stopFinished = true;
      platform.notify();
      await _controller.close();
    } else {
      stopFinished = true;
      platform.notify();
    }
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
  bool acknowledgeStopWithoutEvent = false;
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
    )..acknowledgeStopWithoutEvent = acknowledgeStopWithoutEvent;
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

    test('normalizes uppercase declared service type for native browsing', () {
      const uppercase = [
        PluginMdnsDeclaration(
          serviceType: '_HTTPS._tcp',
          namePrefix: 'Mahlkoenig grinder',
        ),
      ];
      final request = resolvePluginDiscoveryRequest(uppercase, {
        'serviceType': '_HTTPS._tcp',
      });
      expect(request.serviceType, '_https._tcp');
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

    const timedBrowseJs = '''
      function createPlugin(host) {
        return {
          id: "e64.discovery",
          onLoad() {
            host.discovery.browse({
              serviceType: "_https._tcp",
              timeoutMs: 10000
            }).then(() => {}, () => {});
            setTimeout(() => {
              host.emit("timerFired", "late");
              host.discovery.browse({
                serviceType: "_https._tcp",
                timeoutMs: 250
              }).then(() => {}, () => {});
            }, 0);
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
      manager = PluginManager(
        kvStore: FakeKeyValueStoreService(),
        mdnsBrowseStarter: _startBonsoirSession,
      );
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
      'rejected stop request keeps browse blocked until shutdown is confirmed',
      () async {
        await load(browseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final first = platform.actions.single;
        await platform.waitFor(() => first.startCalls == 1);
        first.rejectStop = true;
        await expectLater(
          manager.unloadPlugin('e64.discovery'),
          throwsA(isA<StateError>()),
        );
        expect(first.stopCalls, 2);
        expect(first.isStopped, isFalse);
        expect(platform.active, 1);

        await load(reportBrowseJs);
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

        first.rejectStop = false;
        manager.dispatchEvent('e64.discovery', 'again', const {});
        await platform.waitFor(() => platform.actions.length == 2);
        await platform.waitFor(() => platform.actions[1].startCalls == 1);
        expect(first.isStopped, isTrue);
        expect(first.stopCalls, 5);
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

    test('Darwin acknowledged stop without stopped event returns results and allows later browse', () async {
      await manager.dispose();
      manager = PluginManager(
        kvStore: FakeKeyValueStoreService(),
        mdnsBrowseStarter: _startFastDarwinBonsoirSession,
      );
      platform.acknowledgeStopWithoutEvent = true;
      platform.serviceOnStart = BonsoirService(
        name: 'Mahlkoenig grinder darwin',
        type: '_https._tcp',
        port: 443,
        hostname: 'darwin.local',
        hostAddresses: const ['192.168.30.1'],
      );
      final recorder = _DiscoveryResultRecorder(manager);
      addTearDown(recorder.cancel);
      await load(reportBrowseJs);

      final first = await recorder
          .waitFor(1)
          .timeout(const Duration(seconds: 2));
      expect(first, isA<List<dynamic>>());
      expect(
        (first as List).single,
        containsPair('name', 'Mahlkoenig grinder darwin'),
      );
      expect(platform.actions, hasLength(1));
      expect(platform.actions[0].stopCalls, 1);
      expect(platform.actions[0].isStopped, isTrue);
      expect(platform.active, 0);
      expect(manager.activeDiscoveryCount, 0);

      manager.dispatchEvent('e64.discovery', 'again', const {});
      final second = await recorder
          .waitFor(2)
          .timeout(const Duration(seconds: 2));
      expect(second, isA<List<dynamic>>());
      expect(
        (second as List).single,
        containsPair('name', 'Mahlkoenig grinder darwin'),
      );
      expect(platform.actions, hasLength(2));
      expect(platform.actions[1].isStopped, isTrue);
      expect(platform.active, 0);
      expect(platform.maxActive, 1);
      expect(manager.activeDiscoveryCount, 0);
    });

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
    test('cancelAllOperations cancels timers before awaiting delayed discovery shutdown', () async {
      final events = <String>[];
      final sub = manager.emitStream.listen(
        (event) => events.add(event['event'] as String),
      );
      addTearDown(sub.cancel);
      await load(timedBrowseJs);
      await platform.waitFor(() => platform.actions.length == 1);
      final action = platform.actions.single;
      await platform.waitFor(() => action.startCalls == 1);
      final gate = Completer<void>();
      action.stopGate = gate;

      final cancelFuture = manager.cancelAllOperations();
      await platform.waitFor(() => action.stopCalls == 1);
      await pumpEventQueue();
      expect(events, isNot(contains('timerFired')));
      expect(manager.activeTimerCount, 0);

      gate.complete();
      await cancelFuture;
      await pumpEventQueue();
      expect(events, isNot(contains('timerFired')));
      expect(platform.actions, hasLength(1));
    });

    test(
      'unload cancels timers before awaiting delayed discovery shutdown',
      () async {
        final events = <String>[];
        final sub = manager.emitStream.listen(
          (event) => events.add(event['event'] as String),
        );
        addTearDown(sub.cancel);
        await load(timedBrowseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final action = platform.actions.single;
        await platform.waitFor(() => action.startCalls == 1);
        final gate = Completer<void>();
        action.stopGate = gate;

        final unloadFuture = manager.unloadPlugin('e64.discovery');
        await platform.waitFor(() => action.stopCalls == 1);
        await pumpEventQueue();
        expect(events, isNot(contains('timerFired')));
        expect(manager.activeTimerCount, 0);

        gate.complete();
        await unloadFuture;
        await pumpEventQueue();
        expect(events, isNot(contains('timerFired')));
        expect(platform.actions, hasLength(1));
      },
    );

    test(
      'uppercase manifest declaration starts native browse with lowercase type',
      () async {
        await manager.loadPlugin(
          id: 'e64.discovery',
          manifest: PluginManifest.fromJson(
            _manifestJson(
              discovery: const {
                'mdns': [
                  {'type': '_HTTPS._tcp', 'namePrefix': 'Mahlkoenig grinder'},
                ],
              },
            ),
          ),
          settings: const {},
          jsCode: browseJs,
        );
        await platform.waitFor(() => platform.actions.length == 1);
        final action = platform.actions.single;
        expect(action.type, '_https._tcp');
        await platform.waitFor(() => action.startCalls == 1);
        await manager.unloadPlugin('e64.discovery');
      },
    );

    test(
      'manager disposal cancels unresolved discovery event subscription',
      () async {
        await load(browseJs);
        await platform.waitFor(() => platform.actions.length == 1);
        final action = platform.actions.single;
        await platform.waitFor(() => action.startCalls == 1);
        action.failStop = true;

        await expectLater(manager.dispose(), throwsA(isA<StateError>()));
        await pumpEventQueue();
        expect(action.hasEventSubscription, isFalse);
        expect(manager.activeDiscoveryCount, 0);
        expect(manager.lifecycle, PluginManagerLifecycle.disposed);
        manager = PluginManager(
          kvStore: FakeKeyValueStoreService(),
          mdnsBrowseStarter: _startBonsoirSession,
        );
      },
    );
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
          final session = _startBonsoirSession(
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

    test(
      'immediate stop acknowledgement waits for native stopped callback',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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

          var cancelDone = false;
          Object? cancelError;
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
          expect(session.shutdownConfirmed, isFalse);

          gate.complete();
          async.flushMicrotasks();
          expect(cancelDone, isTrue);
          expect(cancelError, isNull);
          expect(session.shutdownConfirmed, isTrue);
          expect(action.isStopped, isTrue);
        });
      },
    );

    test('Darwin stop acknowledgement confirms after bounded wait without stopped event', () {
      fakeAsync((async) {
        final session = _startDarwinBonsoirSession(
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
        action.acknowledgeStopWithoutEvent = true;

        var cancelDone = false;
        Object? cancelError;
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
        expect(session.shutdownConfirmed, isFalse);

        async.elapse(pluginDiscoveryStopTimeout);
        async.flushMicrotasks();
        expect(cancelDone, isTrue);
        expect(cancelError, isNull);
        expect(session.shutdownConfirmed, isTrue);
        expect(action.isStopped, isTrue);
        expect(action.hasEventSubscription, isFalse);
      });
    });

    test(
      'Darwin delayed stop acknowledgement still confirms after bounded wait',
      () {
        fakeAsync((async) {
          final session = _startDarwinBonsoirSession(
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
          final gate = Completer<void>();
          action.stopGate = gate;
          action.acknowledgeStopWithoutEvent = true;
          action.delayAckAtStopGate = true;

          var cancelDone = false;
          Object? cancelError;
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

          gate.complete();
          async.flushMicrotasks();
          expect(session.shutdownConfirmed, isFalse);
          async.elapse(pluginDiscoveryStopTimeout);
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
          expect(action.hasEventSubscription, isFalse);
        });
      },
    );

    test('Darwin delayed acknowledgement receives full post-ack confirmation window', () {
      fakeAsync((async) {
        final session = _startDarwinBonsoirSession(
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
        final gate = Completer<void>();
        action.stopGate = gate;
        action.acknowledgeStopWithoutEvent = true;
        action.delayAckAtStopGate = true;

        var cancelDone = false;
        Object? cancelError;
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

        async.elapse(const Duration(milliseconds: 1500));
        gate.complete();
        async.flushMicrotasks();
        expect(cancelDone, isFalse);

        async.elapse(const Duration(milliseconds: 499));
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(
          cancelDone,
          isFalse,
          reason: 'initial stop timeout must not shorten the post-ack window',
        );
        expect(session.shutdownConfirmed, isFalse);

        async.elapse(const Duration(milliseconds: 1499));
        expect(cancelDone, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(cancelDone, isTrue);
        expect(cancelError, isNull);
        expect(session.shutdownConfirmed, isTrue);
      });
    });

    test('native stop failure after immediate acknowledgement stays unconfirmed and retries', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        action.failStop = true;

        var cancelDone = false;
        Object? cancelError;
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
        expect(cancelDone, isTrue);
        expect(cancelError, isA<StateError>());
        expect(session.shutdownConfirmed, isFalse);
        expect(action.isStopped, isFalse);
        expect(action.stopCalls, 2);

        action.failStop = false;
        final gate = Completer<void>();
        action.stopGate = gate;
        var retryDone = false;
        Object? retryError;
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
        expect(action.stopCalls, 3);
        expect(retryDone, isFalse);
        expect(session.shutdownConfirmed, isFalse);

        gate.complete();
        async.flushMicrotasks();
        expect(retryDone, isTrue);
        expect(retryError, isNull);
        expect(session.shutdownConfirmed, isTrue);
        expect(action.isStopped, isTrue);
      });
    });

    test('abandon while stop pending never confirms shutdown', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        final gate = Completer<void>();
        action.stopGate = gate;

        var cancelDone = false;
        Object? cancelError;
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
        expect(session.shutdownConfirmed, isFalse);

        var abandonDone = false;
        unawaited(
          session.abandon().then<void>((_) {
            abandonDone = true;
          }),
        );
        async.flushMicrotasks();
        expect(abandonDone, isTrue);
        expect(session.shutdownConfirmed, isFalse);
        expect(cancelDone, isTrue);
        expect(cancelError, isNotNull);
        expect(action.hasEventSubscription, isFalse);

        gate.complete();
        async.flushMicrotasks();
        expect(session.shutdownConfirmed, isFalse);
        expect(action.hasEventSubscription, isFalse);
      });
    });

    test(
      'Darwin abandon after acknowledgement cancels fallback confirmation',
      () {
        fakeAsync((async) {
          final session = _startDarwinBonsoirSession(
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
          action.acknowledgeStopWithoutEvent = true;

          var cancelDone = false;
          Object? cancelError;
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
          expect(session.shutdownConfirmed, isFalse);

          unawaited(session.abandon());
          async.flushMicrotasks();
          expect(cancelDone, isTrue);
          expect(cancelError, isNotNull);
          expect(session.shutdownConfirmed, isFalse);
          expect(action.hasEventSubscription, isFalse);

          async.elapse(pluginDiscoveryStopTimeout);
          async.flushMicrotasks();
          expect(session.shutdownConfirmed, isFalse);
        });
      },
    );

    test('bounds in-flight resolutions and retained results', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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

        final finished = <String>{};
        void finishStartedOutcomes() {
          for (final name in action.resolvedNames.toList()) {
            if (!finished.add(name)) continue;
            action.emitEvent(
              BonsoirDiscoveryServiceResolvedEvent(
                service: BonsoirService(
                  name: name,
                  type: '_https._tcp',
                  port: 443,
                  hostname: 'host.local',
                  hostAddresses: const ['192.168.1.5'],
                ),
              ),
            );
          }
          async.flushMicrotasks();
        }

        action.acknowledgePendingResolves();
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions,
          reason: 'acknowledgements do not release resolution slots',
        );

        while (action.resolveCalls < maxPluginDiscoveryResults) {
          final before = action.resolveCalls;
          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          expect(action.resolveCalls, before);
          finishStartedOutcomes();
          expect(action.resolveCalls, greaterThan(before));
          expect(
            action.resolveCalls,
            lessThanOrEqualTo(maxPluginDiscoveryResults),
          );
        }
        action.acknowledgePendingResolves();
        async.flushMicrotasks();
        expect(action.resolveCalls, maxPluginDiscoveryResults);
        finishStartedOutcomes();
        expect(action.resolveCalls, maxPluginDiscoveryResults);
        expect(
          action.maxInFlightResolves,
          lessThanOrEqualTo(maxInFlightPluginDiscoveryResolutions),
        );
        // Every resolution retained a result, so all 32 slots stay occupied.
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
        expect(action.resolveCalls, maxPluginDiscoveryResults);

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

    test(
      'resolve acknowledgements do not release capacity before outcomes',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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

          for (var i = 0; i < 40; i++) {
            action.emitEvent(
              BonsoirDiscoveryServiceFoundEvent(
                service: BonsoirService(
                  name: 'Mahlkoenig grinder ack $i',
                  type: '_https._tcp',
                  port: 443,
                ),
              ),
            );
          }
          expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions,
            reason: 'native resolve acknowledgements are not outcomes',
          );
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder extra ack',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
          async.flushMicrotasks();
          expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder ack 0',
                type: '_https._tcp',
                port: 443,
                hostname: 'ack0.local',
                hostAddresses: const ['192.168.3.1'],
              ),
            ),
          );
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions + 1,
          );
          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();
        });
      },
    );

    test('resolution failures release capacity for later services', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder failed $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
          expect(action.resolveCalls, i + 1);
          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
          async.flushMicrotasks();
        }
        expect(action.resolveCalls, maxPluginDiscoveryResults);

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
        action.acknowledgePendingResolves();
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

    test('resolve request errors release capacity without double release', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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

        for (var i = 0; i < 18; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder req $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

        action.acknowledgePendingResolves(fail: true);
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions * 2);

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder req 0',
              type: '_https._tcp',
              port: 443,
              hostname: 'req0.local',
              hostAddresses: const ['192.168.4.1'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions * 2,
          reason: 'late outcome after request error must not release twice',
        );

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder req 8',
              type: '_https._tcp',
              port: 443,
              hostname: 'req8.local',
              hostAddresses: const ['192.168.4.8'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions * 2 + 1,
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
      });
    });

    test('TXT-only updates before and after resolution preserve endpoint', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        const name = 'Mahlkoenig grinder txt update';
        const orphan = 'Mahlkoenig grinder txt orphan';

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 0,
              attributes: const {'serial': 'before'},
            ),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: BonsoirService(
              name: orphan,
              type: '_https._tcp',
              port: 0,
              attributes: const {'serial': 'orphan'},
            ),
          ),
        );
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 443,
              hostname: 'txt.local',
              hostAddresses: const ['192.168.12.7'],
              attributes: const {'model': 'x'},
            ),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 0,
              attributes: const {'serial': 'after'},
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();

        expect(error, isNull);
        expect(result, isNotNull);
        expect(result, hasLength(1));
        final service = result!.single;
        expect(service.name, name);
        expect(service.port, 443);
        expect(service.host, 'txt.local');
        expect(service.addresses, ['192.168.12.7']);
        expect(service.txt['serial'], 'after');
        expect(service.txt['model'], isNull);
        expect(service.txt.containsKey('model'), isFalse);
        expect(result!.map((service) => service.name), isNot(contains(orphan)));
      });
    });

    test(
      'stale resolution does not overwrite newer complete update endpoint',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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
          const name = 'Mahlkoenig grinder stale resolution';

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: name, type: '_https._tcp', port: 0),
            ),
          );
          action.emitEvent(
            BonsoirDiscoveryServiceUpdatedEvent(
              service: BonsoirService(
                name: name,
                type: '_https._tcp',
                port: 8443,
                hostname: 'fresh.local',
                hostAddresses: const ['192.168.20.2'],
                attributes: const {'serial': 'fresh'},
              ),
            ),
          );
          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: name,
                type: '_https._tcp',
                port: 443,
                hostname: 'old.local',
                hostAddresses: const ['192.168.20.1'],
                attributes: const {'serial': 'old', 'deleted': 'yes'},
              ),
            ),
          );
          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();

          expect(error, isNull);
          expect(result, isNotNull);
          final service = result!.single;
          expect(service.port, 8443);
          expect(service.host, 'fresh.local');
          expect(service.addresses, ['192.168.20.2']);
          expect(service.txt, {'serial': 'fresh'});
        });
      },
    );

    test('pending TXT-only update replaces stale resolver metadata', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        const name = 'Mahlkoenig grinder pending txt';

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 0,
              attributes: const {'serial': 'current'},
            ),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 443,
              hostname: 'pending.local',
              hostAddresses: const ['192.168.21.1'],
              attributes: const {'serial': 'stale', 'deleted': 'yes'},
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();

        expect(error, isNull);
        expect(result, isNotNull);
        final service = result!.single;
        expect(service.host, 'pending.local');
        expect(service.port, 443);
        expect(service.txt, {'serial': 'current'});
      });
    });

    test(
      'failed resolution clears pending TXT metadata for later attempts',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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
          const name = 'Mahlkoenig grinder txt retry';

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: name, type: '_https._tcp', port: 0),
            ),
          );
          action.emitEvent(
            BonsoirDiscoveryServiceUpdatedEvent(
              service: BonsoirService(
                name: name,
                type: '_https._tcp',
                port: 0,
                attributes: const {'serial': 'old'},
              ),
            ),
          );
          action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
          async.flushMicrotasks();

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: name, type: '_https._tcp', port: 0),
            ),
          );
          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: name,
                type: '_https._tcp',
                port: 443,
                hostname: 'retry-txt.local',
                hostAddresses: const ['192.168.22.1'],
                attributes: const {'serial': 'new'},
              ),
            ),
          );
          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();

          expect(error, isNull);
          expect(result, isNotNull);
          final service = result!.single;
          expect(service.host, 'retry-txt.local');
          expect(service.txt, {'serial': 'new'});
        });
      },
    );

    test('late released failure preserves pending TXT for queued same-name attempt', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        const name = 'Mahlkoenig grinder queued txt';

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 0,
              attributes: const {'serial': 'queued-new'},
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, 1);

        action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
        async.flushMicrotasks();
        expect(action.resolveCalls, 2);

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 443,
              hostname: 'queued-txt.local',
              hostAddresses: const ['192.168.23.1'],
              attributes: const {'serial': 'resolver-stale'},
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();

        expect(error, isNull);
        expect(result, isNotNull);
        final service = result!.single;
        expect(service.host, 'queued-txt.local');
        expect(service.txt, {'serial': 'queued-new'});
      });
    });

    test('late rejected resolve future preserves pending TXT for queued same-name attempt', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        const name = 'Mahlkoenig grinder queued rejection txt';

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 0),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 0,
              attributes: const {'serial': 'queued-new'},
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, 1);

        action.acknowledgeNamedResolve(name, fail: true);
        async.flushMicrotasks();
        expect(action.resolveCalls, 2);

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 443,
              hostname: 'queued-reject.local',
              hostAddresses: const ['192.168.23.2'],
              attributes: const {'serial': 'resolver-stale'},
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();

        expect(error, isNull);
        expect(result, isNotNull);
        final service = result!.single;
        expect(service.host, 'queued-reject.local');
        expect(service.txt, {'serial': 'queued-new'});
      });
    });

    test('service loss releases retained results and queued capacity', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        action.acknowledgePendingResolves();
        async.flushMicrotasks();
        expect(action.resolveCalls, 1);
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

    test('in-flight loss releases capacity and late outcome does not double release', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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

        for (var i = 0; i < 10; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder lost $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        action.acknowledgePendingResolves();
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder lost 0',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions,
          reason: 'loss releases result capacity but retains the native slot',
        );
        action.acknowledgePendingResolves();
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder lost 0',
              type: '_https._tcp',
              port: 443,
              hostname: 'lost0.local',
              hostAddresses: const ['192.168.5.1'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions + 1,
          reason: 'late outcome frees the retained native slot once',
        );

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder lost 8',
              type: '_https._tcp',
              port: 443,
              hostname: 'lost8.local',
              hostAddresses: const ['192.168.5.8'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions + 2);
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
        expect(
          result!.map((service) => service.name),
          isNot(contains('Mahlkoenig grinder lost 0')),
        );
        expect(
          result!.map((service) => service.name),
          contains('Mahlkoenig grinder lost 8'),
        );
      });
    });

    test(
      'out-of-order resolution failure aborts browsing instead of guessing',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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

          for (final name in [
            'Mahlkoenig grinder ooo A',
            'Mahlkoenig grinder ooo B',
          ]) {
            action.emitEvent(
              BonsoirDiscoveryServiceFoundEvent(
                service: BonsoirService(
                  name: name,
                  type: '_https._tcp',
                  port: 443,
                ),
              ),
            );
          }
          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          expect(action.resolveCalls, 2);

          action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
          async.flushMicrotasks();
          expect(error, isA<StateError>());
          expect(result, isNull);
        });
      },
    );

    test('failure with lost tombstone and live attempts aborts instead of guessing', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
          '_https._tcp',
          const Duration(seconds: 1),
          (name) => name.startsWith('Mahlkoenig grinder'),
        );
        Object? error;
        unawaited(
          session.result.then<void>(
            (_) {},
            onError: (Object e, StackTrace _) {
              error = e;
            },
          ),
        );
        async.flushMicrotasks();
        final action = platform.actions.single;

        for (var i = 0; i < 10; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder lostfail $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        action.acknowledgePendingResolves();
        async.flushMicrotasks();
        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder lostfail 0',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();

        action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
        async.flushMicrotasks();
        expect(error, isA<StateError>());
      });
    });

    test(
      'rejected resolution submissions leave no tombstone for later failures',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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
          const a = 'Mahlkoenig grinder rejected A';
          const b = 'Mahlkoenig grinder rejected B';
          const c = 'Mahlkoenig grinder rejected C';

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: a, type: '_https._tcp', port: 443),
            ),
          );
          expect(action.resolveCalls, 1);
          action.acknowledgeNamedResolve(a, fail: true);
          async.flushMicrotasks();
          expect(session.debugTrackedResolutionStateCount, 0);
          action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
          async.flushMicrotasks();

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: b, type: '_https._tcp', port: 443),
            ),
          );
          expect(action.resolveCalls, 2);
          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          expect(session.debugTrackedResolutionStateCount, 1);
          action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
          async.flushMicrotasks();
          expect(session.debugTrackedResolutionStateCount, 0);

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: c, type: '_https._tcp', port: 443),
            ),
          );
          expect(action.resolveCalls, 3);
          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: c,
                type: '_https._tcp',
                port: 443,
                hostname: 'rejectedc.local',
                hostAddresses: const ['192.168.13.3'],
              ),
            ),
          );
          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();
          expect(error, isNull);
          expect(result, isNotNull);
          expect(result!.single.name, c);
        });
      },
    );

    test(
      'pre-populated host addresses retain results without native outcomes',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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

          for (var i = 0; i < 40; i++) {
            action.emitEvent(
              BonsoirDiscoveryServiceFoundEvent(
                service: BonsoirService(
                  name: 'Mahlkoenig grinder ready $i',
                  type: '_https._tcp',
                  port: 443,
                  hostname: 'ready$i.local',
                  hostAddresses: ['192.168.7.${(i % 200) + 1}'],
                ),
              ),
            );
          }
          async.flushMicrotasks();
          expect(action.resolveCalls, 0);
          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();
          expect(error, isNull);
          expect(result, isNotNull);
          expect(result, hasLength(maxPluginDiscoveryResults));
          expect(
            result!.map((service) => service.name),
            contains('Mahlkoenig grinder ready 0'),
          );
          expect(
            result!.map((service) => service.name),
            isNot(contains('Mahlkoenig grinder ready 32')),
          );
        });
      },
    );

    test(
      'stream error before stop is consumed as shutdown failure without wait',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
            '_https._tcp',
            const Duration(seconds: 10),
            (_) => true,
          );
          var resultDone = false;
          Object? resultError;
          unawaited(
            session.result.then<void>(
              (_) {
                resultDone = true;
              },
              onError: (Object e, StackTrace _) {
                resultDone = true;
                resultError = e;
              },
            ),
          );
          async.flushMicrotasks();
          final action = platform.actions.single;
          action.suppressStopOutcome = true;

          action.emitError(StateError('stream failed'));
          async.flushMicrotasks();
          expect(resultDone, isTrue);
          expect(resultError, isNotNull);
          expect(session.shutdownConfirmed, isFalse);
          expect(action.stopCalls, 1);

          var cancelDone = false;
          Object? cancelError;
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
          expect(cancelDone, isTrue);
          expect(cancelError, isA<StateError>());
          expect(action.stopCalls, 2);
          expect(session.shutdownConfirmed, isFalse);
        });
      },
    );

    test(
      'stream closure before stop is consumed as shutdown failure without wait',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
            '_https._tcp',
            const Duration(seconds: 10),
            (_) => true,
          );
          var resultDone = false;
          Object? resultError;
          unawaited(
            session.result.then<void>(
              (_) {
                resultDone = true;
              },
              onError: (Object e, StackTrace _) {
                resultDone = true;
                resultError = e;
              },
            ),
          );
          async.flushMicrotasks();
          final action = platform.actions.single;
          action.suppressStopOutcome = true;

          action.closeEventStream();
          async.flushMicrotasks();
          expect(resultDone, isTrue);
          expect(resultError, isNotNull);
          expect(session.shutdownConfirmed, isFalse);
          expect(action.stopCalls, 1);

          var cancelDone = false;
          Object? cancelError;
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
          expect(cancelDone, isTrue);
          expect(cancelError, isA<StateError>());
          expect(action.stopCalls, 2);
          expect(session.shutdownConfirmed, isFalse);
        });
      },
    );

    test('rejected stop request stays unconfirmed and retries', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        action.rejectStop = true;

        var cancelDone = false;
        Object? cancelError;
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
        expect(cancelDone, isTrue);
        expect(cancelError, isA<StateError>());
        expect(session.shutdownConfirmed, isFalse);
        expect(action.isStopped, isFalse);
        expect(action.stopCalls, 2);

        action.rejectStop = false;
        final gate = Completer<void>();
        action.stopGate = gate;
        var retryDone = false;
        Object? retryError;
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
        expect(action.stopCalls, 3);
        expect(retryDone, isFalse);
        expect(session.shutdownConfirmed, isFalse);

        gate.complete();
        async.flushMicrotasks();
        expect(retryDone, isTrue);
        expect(retryError, isNull);
        expect(session.shutdownConfirmed, isTrue);
        expect(action.isStopped, isTrue);
      });
    });

    test('Lost A then Found A defers replacement until old outcome consumed', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        const a = 'Mahlkoenig grinder reuse A';
        const b = 'Mahlkoenig grinder reuse B';

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: a, type: '_https._tcp', port: 443),
          ),
        );
        for (var i = 0; i < 8; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder reuse filler $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);
        action.acknowledgePendingResolves();
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(name: a, type: '_https._tcp', port: 443),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions,
          reason: 'loss retains the native request slot',
        );

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: a, type: '_https._tcp', port: 443),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: b, type: '_https._tcp', port: 443),
          ),
        );
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder reuse filler 0',
              type: '_https._tcp',
              port: 443,
              hostname: 'filler0.local',
              hostAddresses: const ['192.168.8.1'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions + 1);
        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder reuse filler 1',
              type: '_https._tcp',
              port: 443,
              hostname: 'filler1.local',
              hostAddresses: const ['192.168.8.2'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions + 2);
        action.acknowledgePendingResolves();
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: a,
              type: '_https._tcp',
              port: 443,
              hostname: 'old-reuse.local',
              hostAddresses: const ['192.168.8.50'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions + 3,
          reason:
              'old outcome consumes tombstone and starts deferred replacement',
        );
        action.acknowledgePendingResolves();
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: a,
              type: '_https._tcp',
              port: 443,
              hostname: 'fresh-reuse.local',
              hostAddresses: const ['192.168.8.51'],
            ),
          ),
        );
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
        final reused = result!.where((service) => service.name == a).toList();
        expect(reused, hasLength(1));
        expect(reused.single.host, 'fresh-reuse.local');
        expect(reused.single.addresses, ['192.168.8.51']);
      });
    });

    test(
      'request error A then Found A then Resolved A releases live attempt',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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
          const a = 'Mahlkoenig grinder retry A';
          const b = 'Mahlkoenig grinder retry B';
          const c = 'Mahlkoenig grinder retry C';

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: a, type: '_https._tcp', port: 443),
            ),
          );
          for (var i = 0; i < 9; i++) {
            action.emitEvent(
              BonsoirDiscoveryServiceFoundEvent(
                service: BonsoirService(
                  name: 'Mahlkoenig grinder retry filler $i',
                  type: '_https._tcp',
                  port: 443,
                ),
              ),
            );
          }
          expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);
          action.acknowledgeNamedResolve(a, fail: true);
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions + 1,
          );

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: a, type: '_https._tcp', port: 443),
            ),
          );
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: b, type: '_https._tcp', port: 443),
            ),
          );
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: c, type: '_https._tcp', port: 443),
            ),
          );
          async.flushMicrotasks();

          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder retry filler 0',
                type: '_https._tcp',
                port: 443,
                hostname: 'retryf0.local',
                hostAddresses: ['192.168.9.1'],
              ),
            ),
          );
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions + 2,
          );
          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder retry filler 1',
                type: '_https._tcp',
                port: 443,
                hostname: 'retryf1.local',
                hostAddresses: ['192.168.9.2'],
              ),
            ),
          );
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions + 3,
          );
          action.acknowledgePendingResolves();
          async.flushMicrotasks();

          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: a,
                type: '_https._tcp',
                port: 443,
                hostname: 'retrya.local',
                hostAddresses: ['192.168.9.50'],
              ),
            ),
          );
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions + 4,
            reason: 'live attempt for A must release and start queued B',
          );

          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: a,
                type: '_https._tcp',
                port: 443,
                hostname: 'retrya-old.local',
                hostAddresses: ['192.168.9.51'],
              ),
            ),
          );
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions + 4,
            reason: 'stale old outcome must not release another slot',
          );

          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: b,
                type: '_https._tcp',
                port: 443,
                hostname: 'retryb.local',
                hostAddresses: ['192.168.9.60'],
              ),
            ),
          );
          async.flushMicrotasks();
          expect(
            action.resolveCalls,
            maxInFlightPluginDiscoveryResolutions + 5,
          );

          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();
          expect(error, isNull);
          expect(result, isNotNull);
          expect(result!.map((service) => service.name), contains(a));
        });
      },
    );

    test('resolution tombstones stay bounded across Found/Lost churn', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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

        for (var i = 0; i < 500; i++) {
          final name = 'Mahlkoenig grinder churn $i';
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: name,
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
          action.emitEvent(
            BonsoirDiscoveryServiceLostEvent(
              service: BonsoirService(
                name: name,
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);
        expect(
          session.debugTrackedResolutionStateCount,
          lessThanOrEqualTo(
            maxInFlightPluginDiscoveryResolutions +
                maxPluginDiscoveryResolutionTombstones,
          ),
        );

        action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
      });
    });

    test('service loss retains native request slot until outcome frees it', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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

        for (var i = 0; i < maxInFlightPluginDiscoveryResolutions; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder slot $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        action.acknowledgePendingResolves();
        async.flushMicrotasks();
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder slot 0',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder slot queued',
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions,
          reason: 'lost native request still occupies its request slot',
        );

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder slot 0',
              type: '_https._tcp',
              port: 443,
              hostname: 'slot0.local',
              hostAddresses: const ['192.168.14.1'],
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions + 1,
          reason: 'late outcome frees the slot and starts the queued service',
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
        expect(
          result!.map((service) => service.name),
          isNot(contains('Mahlkoenig grinder slot 0')),
        );
      });
    });

    test('non-matching Lost events do not consume lost tombstone budget', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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

        for (var i = 0; i < maxPluginDiscoveryResolutionTombstones; i++) {
          final name = 'Mahlkoenig grinder lost budget $i';
          final service = BonsoirService(
            name: name,
            type: '_https._tcp',
            port: 443,
            hostAddresses: const ['192.168.10.1'],
          );
          action.emitEvent(BonsoirDiscoveryServiceFoundEvent(service: service));
          action.emitEvent(BonsoirDiscoveryServiceLostEvent(service: service));
        }
        async.flushMicrotasks();
        expect(action.resolveCalls, 0);
        expect(
          session.debugTrackedResolutionStateCount,
          maxPluginDiscoveryResolutionTombstones,
        );

        for (var i = 0; i < 200; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceLostEvent(
              service: BonsoirService(
                name: 'Other peer $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        async.flushMicrotasks();
        expect(
          session.debugTrackedResolutionStateCount,
          maxPluginDiscoveryResolutionTombstones,
        );

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder lost budget 0',
              type: '_https._tcp',
              port: 443,
              hostname: 'lostbudget.local',
              hostAddresses: const ['192.168.10.50'],
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(error, isNull);
        expect(result, isNotNull);
        expect(
          result!.map((service) => service.name),
          isNot(contains('Mahlkoenig grinder lost budget 0')),
        );
        expect(result, isEmpty);
      });
    });

    test(
      'late ResolvedEvent consumes lost tombstone position before new attempts',
      () {
        fakeAsync((async) {
          final session = _startBonsoirSession(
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
          const a = 'Mahlkoenig grinder fifo A';
          const b = 'Mahlkoenig grinder fifo B';
          const c = 'Mahlkoenig grinder fifo C';

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: a, type: '_https._tcp', port: 443),
            ),
          );
          expect(action.resolveCalls, 1);
          action.emitEvent(
            BonsoirDiscoveryServiceLostEvent(
              service: BonsoirService(name: a, type: '_https._tcp', port: 443),
            ),
          );
          async.flushMicrotasks();

          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: a,
                type: '_https._tcp',
                port: 443,
                hostname: 'fifo-a.local',
                hostAddresses: const ['192.168.11.1'],
              ),
            ),
          );
          async.flushMicrotasks();

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: b, type: '_https._tcp', port: 443),
            ),
          );
          async.flushMicrotasks();
          expect(action.resolveCalls, 2);

          action.emitEvent(const BonsoirDiscoveryServiceResolveFailedEvent());
          async.flushMicrotasks();
          expect(error, isNull);

          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(name: c, type: '_https._tcp', port: 443),
            ),
          );
          async.flushMicrotasks();
          expect(action.resolveCalls, 3);
          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          action.emitEvent(
            BonsoirDiscoveryServiceResolvedEvent(
              service: BonsoirService(
                name: c,
                type: '_https._tcp',
                port: 443,
                hostname: 'fifoc.local',
                hostAddresses: const ['192.168.11.3'],
              ),
            ),
          );
          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();
          expect(error, isNull);
          expect(result, isNotNull);
          expect(result!.single.name, c);
          expect(result!.map((service) => service.name), isNot(contains(a)));
        });
      },
    );

    test('rejecting a lost attempt releases its native slot and starts queued work', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        const lost = 'Mahlkoenig grinder reject-lost A';
        const queued = 'Mahlkoenig grinder reject-lost queued';

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: lost, type: '_https._tcp', port: 443),
          ),
        );
        for (var i = 0; i < maxInFlightPluginDiscoveryResolutions - 1; i++) {
          action.emitEvent(
            BonsoirDiscoveryServiceFoundEvent(
              service: BonsoirService(
                name: 'Mahlkoenig grinder reject-lost filler $i',
                type: '_https._tcp',
                port: 443,
              ),
            ),
          );
        }
        expect(action.resolveCalls, maxInFlightPluginDiscoveryResolutions);

        action.emitEvent(
          BonsoirDiscoveryServiceLostEvent(
            service: BonsoirService(name: lost, type: '_https._tcp', port: 443),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: queued,
              type: '_https._tcp',
              port: 443,
            ),
          ),
        );
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions,
          reason: 'lost native request still occupies its request slot',
        );

        action.acknowledgeNamedResolve(lost, fail: true);
        async.flushMicrotasks();
        expect(
          action.resolveCalls,
          maxInFlightPluginDiscoveryResolutions + 1,
          reason: 'rejecting the lost attempt frees its native slot',
        );

        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
      });
    });

    test('events with undeclared service types are ignored', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        const name = 'Mahlkoenig grinder typed';

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(
              name: 'Mahlkoenig grinder wrong type found',
              type: '_ipp._tcp',
              port: 443,
            ),
          ),
        );
        expect(action.resolveCalls, 0);

        action.emitEvent(
          BonsoirDiscoveryServiceFoundEvent(
            service: BonsoirService(name: name, type: '_https._tcp', port: 443),
          ),
        );
        expect(action.resolveCalls, 1);
        action.acknowledgePendingResolves();
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: name,
              type: '_ipp._tcp',
              port: 443,
              hostname: 'wrong-type.local',
              hostAddresses: const ['192.168.15.1'],
            ),
          ),
        );
        action.emitEvent(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: BonsoirService(
              name: name,
              type: '_ipp._tcp',
              port: 443,
              hostname: 'wrong-type.local',
              hostAddresses: const ['192.168.15.1'],
              attributes: const {'wrong': 'yes'},
            ),
          ),
        );
        async.flushMicrotasks();

        action.emitEvent(
          BonsoirDiscoveryServiceResolvedEvent(
            service: BonsoirService(
              name: name,
              type: '_https._tcp',
              port: 443,
              hostname: 'right-type.local',
              hostAddresses: const ['192.168.15.2'],
            ),
          ),
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();

        expect(error, isNull);
        expect(result, isNotNull);
        expect(result, hasLength(1));
        expect(result!.single.name, name);
        expect(result!.single.host, 'right-type.local');
        expect(result!.single.addresses, ['192.168.15.2']);
        expect(result!.single.txt.containsKey('wrong'), isFalse);
      });
    });

    test('queued service loss releases resolution capacity', () {
      fakeAsync((async) {
        final session = _startBonsoirSession(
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
        final completed = <String>{};
        var rounds = 0;
        while (!action.resolvedNames.contains(
              'Mahlkoenig grinder replacement',
            ) &&
            rounds < maxPluginDiscoveryResults + 1) {
          action.acknowledgePendingResolves();
          async.flushMicrotasks();
          for (final name in action.resolvedNames.toList()) {
            if (!completed.add(name)) continue;
            action.emitEvent(
              BonsoirDiscoveryServiceResolvedEvent(
                service: BonsoirService(
                  name: name,
                  type: '_https._tcp',
                  port: 443,
                  hostname: 'queued.local',
                  hostAddresses: const ['192.168.6.1'],
                ),
              ),
            );
          }
          async.flushMicrotasks();
          rounds++;
        }
        action.acknowledgePendingResolves();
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
