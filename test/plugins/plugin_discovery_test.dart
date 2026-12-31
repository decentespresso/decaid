import 'dart:async';
import 'dart:convert';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_discovery.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

import 'plugin_test_helpers.dart';

class _FakeBonsoirAction extends BonsoirAction<BonsoirDiscoveryEvent> {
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
  bool _ready = false;
  bool _started = false;
  bool _stopped = false;
  int initializeCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;

  @override
  Stream<BonsoirDiscoveryEvent>? get eventStream =>
      _ready ? _controller.stream : null;

  @override
  bool get isReady => _ready && !_stopped;

  @override
  bool get isStopped => _stopped;

  @override
  Future<void> initialize() async {
    initializeCalls++;
    platform.events.add('initialize:$index');
    if (platform.hangInitializeFirst && index == 0) {
      return Completer<void>().future;
    }
    _ready = true;
  }

  @override
  Future<void> start() async {
    startCalls++;
    platform.events.add('start:$index');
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
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    platform.events.add('stop:$index');
    if (!_stopped) {
      _stopped = true;
      if (_started) {
        platform.active--;
      }
    }
    if (!_controller.isClosed) await _controller.close();
  }
}

class _FakeBonsoirPlatform extends BonsoirPlatformInterface {
  final List<_FakeBonsoirAction> actions = [];
  final List<String> events = [];
  bool hangInitializeFirst = false;
  bool hangStartFirst = false;
  BonsoirService? serviceOnStart;
  int active = 0;
  int maxActive = 0;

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
    events.add('create:${action.index}');
    return action;
  }

  @override
  BonsoirAction<BonsoirBroadcastEvent> createBroadcastAction(
    BonsoirService service, {
    bool printLogs = false,
  }) => throw UnimplementedError();
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final watch = Stopwatch()..start();
  while (!predicate()) {
    if (watch.elapsed > timeout) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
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
      await _waitUntil(() => platform.actions.length == 1);
      await _waitUntil(() => platform.actions.single.startCalls == 1);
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
      await _waitUntil(() => platform.actions.length == 2);
      await _waitUntil(() => platform.actions[1].startCalls == 1);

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
        final subscription = manager.emitStream.listen((event) {
          if (event['event'] == 'result') results.add(event['payload']);
        });
        addTearDown(subscription.cancel);

        await load(reportBrowseJs);
        await _waitUntil(() => results.isNotEmpty);
        final first = jsonDecode(results.first as String) as Map;
        expect(first['error'], 'Discovery timed out');
        expect(first['code'], isNull);
        expect(platform.actions, hasLength(1));
        expect(platform.actions.single.stopCalls, 1);
        expect(platform.actions.single.isStopped, isTrue);
        expect(platform.active, 0);
        expect(manager.activePendingOperationCount, 0);

        manager.dispatchEvent('e64.discovery', 'again', const {});
        await _waitUntil(() => results.length >= 2);
        final second = jsonDecode(results[1] as String) as List;
        expect(second.single, containsPair('name', 'Mahlkoenig grinder E64'));
        expect(platform.actions, hasLength(2));
        expect(platform.actions[0].isStopped, isTrue);
        expect(platform.actions[1].stopCalls, 1);
        expect(platform.active, 0);
      });
    }
  });
}
