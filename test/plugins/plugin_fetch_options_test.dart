import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';

import 'plugin_test_helpers.dart';

void main() {
  late PluginManager manager;

  Future<HttpServer> startServer(
    Future<void> Function(HttpRequest) handler,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      try {
        await handler(req);
        await req.response.close();
      } catch (_) {
        try {
          req.response.close();
        } catch (_) {}
      }
    });
    return server;
  }

  setUp(() {
    manager = PluginManager(
      kvStore: FakeKeyValueStoreService(),
      fetchTimeout: const Duration(seconds: 5),
    );
  });

  tearDown(() async => manager.dispose());

  Future<String> runPlugin(String jsCode) async {
    final result = Completer<String>();
    final sub = manager.emitStream.listen((e) {
      if (!result.isCompleted) result.complete(e['payload'] as String);
    });
    await manager.loadPlugin(
      id: 'fetch.plugin',
      manifest: testManifest('fetch.plugin'),
      settings: {},
      jsCode: jsCode,
    );
    final value = await result.future
        .timeout(const Duration(seconds: 10))
        .whenComplete(sub.cancel);
    await sub.cancel();
    return value;
  }

  group('redirect', () {
    test('redirect "error" rejects with TypeError on 3xx', () async {
      var targetHit = false;
      final server = await startServer((req) async {
        if (req.uri.path == '/target') {
          targetHit = true;
          req.response.write('arrived');
        } else {
          req.response.statusCode = 302;
          req.response.headers.set('Location', '/target');
        }
      });
      addTearDown(server.close);

      final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              fetch("http://127.0.0.1:${server.port}/start", { redirect: "error" })
                .then((res) => host.emit("result", "unexpected:" + res.status))
                .catch((e) => host.emit("result",
                  "err:" + e.name + ":" + (e instanceof TypeError) + ":" + e.message));
            }
          };
        }
      ''');

      expect(result, startsWith('err:TypeError:true:'));
      expect(result, contains('redirect'));
      expect(result, isNot(contains('Instance of')));
      expect(targetHit, isFalse);
      expect(manager.activePendingOpCount, 0);
    });

    test(
      'redirect "follow" (default) follows redirects and sets redirected',
      () async {
        final server = await startServer((req) async {
          if (req.uri.path == '/target') {
            req.response.write('arrived');
          } else {
            req.response.statusCode = 302;
            req.response.headers.set('Location', '/target');
          }
        });
        addTearDown(server.close);

        final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              fetch("http://127.0.0.1:${server.port}/start")
                .then((res) => res.text().then((t) =>
                  host.emit("result", "ok:" + res.redirected + ":" + t)))
                .catch((e) => host.emit("result", "err:" + e.message));
            }
          };
        }
      ''');

        expect(result, 'ok:true:arrived');
        expect(manager.activePendingOpCount, 0);
      },
    );

    test('non-redirect response has redirected false', () async {
      final server = await startServer((req) async {
        req.response.write('direct');
      });
      addTearDown(server.close);

      final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              fetch("http://127.0.0.1:${server.port}/direct")
                .then((res) => host.emit("result", "redirected:" + res.redirected))
                .catch((e) => host.emit("result", "err:" + e.message));
            }
          };
        }
      ''');

      expect(result, 'redirected:false');
      expect(manager.activePendingOpCount, 0);
    });

    test('invalid redirect value rejects with TypeError', () async {
      final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              fetch("http://127.0.0.1:1/x", { redirect: "manual" })
                .then(() => host.emit("result", "unexpected"))
                .catch((e) => host.emit("result", "err:" + e.name + ":" + e.message));
            }
          };
        }
      ''');

      expect(result, startsWith('err:TypeError:'));
      expect(result, contains('redirect'));
    });
  });

  group('signal (cancellation)', () {
    test('pre-aborted signal rejects without sending', () async {
      var requests = 0;
      final server = await startServer((req) async {
        requests += 1;
        req.response.write('unexpected');
      });
      addTearDown(server.close);

      final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              var controller = { aborted: false, _listener: null };
              controller.abort = function() {
                controller.aborted = true;
                if (controller._listener) controller._listener();
              };
              var signal = {
                get aborted() { return controller.aborted; },
                addEventListener: function(type, fn) { controller._listener = fn; }
              };
              controller.abort();
              fetch("http://127.0.0.1:${server.port}/data", { signal: signal })
                .then(() => host.emit("result", "unexpected"))
                .catch((e) => host.emit("result", "err:" + e.name + ":" + e.message));
            }
          };
        }
      ''');

      expect(result, startsWith('err:AbortError:'));
      expect(result, contains('aborted'));
      expect(requests, 0);
      expect(manager.activePendingOpCount, 0);
    });

    test('in-flight abort settles the promise', () async {
      final requestReceived = Completer<void>();
      final holdResponse = Completer<void>();
      final server = await startServer((req) async {
        requestReceived.complete();
        await holdResponse.future;
        req.response.write('too late');
      });
      addTearDown(() {
        if (!holdResponse.isCompleted) holdResponse.complete();
        server.close(force: true);
      });

      final result = Completer<String>();
      final sub = manager.emitStream.listen((e) {
        if (!result.isCompleted) result.complete(e['payload'] as String);
      });
      addTearDown(sub.cancel);

      await manager.loadPlugin(
        id: 'fetch.plugin',
        manifest: testManifest('fetch.plugin'),
        settings: {},
        jsCode:
            '''
          function createPlugin(host) {
            return {
              id: "fetch.plugin",
              onLoad() {
                var controller = { aborted: false, _listener: null };
                controller.abort = function() {
                  controller.aborted = true;
                  if (controller._listener) controller._listener();
                };
                var signal = {
                  get aborted() { return controller.aborted; },
                  addEventListener: function(type, fn) { controller._listener = fn; }
                };
                fetch("http://127.0.0.1:${server.port}/slow", { signal: signal })
                  .then(() => host.emit("result", "unexpected"))
                  .catch((e) => host.emit("result", "err:" + e.name + ":" + e.message));
                // Use setTimeout to abort after a short delay, so the abort
                // is dispatched through the normal realm evaluate path that
                // flushes pending JS jobs.
                setTimeout(function() { controller.abort(); }, 50);
              }
            };
          }
        ''',
      );

      await requestReceived.future;
      final value = await result.future.timeout(const Duration(seconds: 5));
      expect(value, startsWith('err:AbortError:'));
      expect(value, contains('aborted'));
      await pumpEventQueue();
      expect(manager.activePendingOpCount, 0);
    });

    test('abort before the connection opens sends nothing', () async {
      final paths = <String>[];
      final server = await startServer((req) async {
        paths.add(req.uri.path);
        await req.drain<void>();
      });
      addTearDown(() => server.close(force: true));

      final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              var abort;
              var signal = {
                aborted: false,
                addEventListener: function(type, fn) { abort = fn; }
              };
              var base = "http://127.0.0.1:${server.port}";
              var name;
              var upload = fetch(base + "/upload", {
                method: "POST", body: "private", signal: signal
              }).catch((e) => { name = e.name; });
              abort();
              upload
                .then(() => fetch(base + "/after"))
                .then(() => host.emit("result", name));
            }
          };
        }
      ''');

      expect(result, 'AbortError');
      expect(paths, ['/after']);
      expect(manager.activePendingOpCount, 0);
    });

    test('abort while the body downloads closes the connection', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final headersSent = Completer<void>();
      final closed = Completer<void>();
      server.listen((socket) {
        socket.listen(
          (_) async {
            socket.write(
              'HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\npartial',
            );
            await socket.flush();
            headersSent.complete();
          },
          onDone: () {
            if (!closed.isCompleted) closed.complete();
            socket.destroy();
          },
          onError: (_) {
            if (!closed.isCompleted) closed.complete();
          },
        );
      });
      addTearDown(server.close);

      final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              var abort;
              var signal = {
                aborted: false,
                addEventListener: function(type, fn) { abort = fn; }
              };
              fetch("http://127.0.0.1:${server.port}/large", { signal: signal })
                .catch((e) => host.emit("result", e.name));
              setTimeout(function() { abort(); }, 200);
            }
          };
        }
      ''');

      expect(headersSent.isCompleted, isTrue);
      expect(result, 'AbortError');
      await closed.future.timeout(const Duration(seconds: 2));
      expect(manager.activePendingOpCount, 0);
    });

    test('a settled fetch removes its abort listener', () async {
      final server = await startServer((req) async {
        req.response.write('ok');
      });
      addTearDown(server.close);

      final result = await runPlugin('''
        function createPlugin(host) {
          return {
            id: "fetch.plugin",
            onLoad() {
              var listeners = [];
              var signal = {
                aborted: false,
                addEventListener: function(type, fn) { listeners.push(fn); },
                removeEventListener: function(type, fn) {
                  listeners = listeners.filter((other) => other !== fn);
                }
              };
              var url = "http://127.0.0.1:${server.port}/data";
              var during;
              var first = fetch(url, { signal: signal });
              during = listeners.length;
              first.then(() => {
                var completed = listeners.length;
                var second = fetch(url, { signal: signal });
                listeners[0]();
                second.catch(() => host.emit("result",
                  during + ":" + completed + ":" + listeners.length));
              });
            }
          };
        }
      ''');

      expect(result, '1:0:0');
    });

    test('abort does not affect other plugins', () async {
      final requestReceived = Completer<void>();
      final holdResponse = Completer<void>();
      final server = await startServer((req) async {
        if (req.uri.path == '/slow') {
          requestReceived.complete();
          await holdResponse.future;
          req.response.write('too late');
        } else {
          req.response.write('ok');
        }
      });
      addTearDown(() {
        if (!holdResponse.isCompleted) holdResponse.complete();
        server.close(force: true);
      });

      final results = <String, Completer<String>>{
        'a.plugin': Completer<String>(),
        'b.plugin': Completer<String>(),
      };
      final sub = manager.emitStream.listen((e) {
        final pluginId = e['pluginId'] as String;
        final c = results[pluginId];
        if (c != null && !c.isCompleted) c.complete(e['payload'] as String);
      });
      addTearDown(sub.cancel);

      // Plugin a will be aborted after a short delay.
      await manager.loadPlugin(
        id: 'a.plugin',
        manifest: testManifest('a.plugin'),
        settings: {},
        jsCode:
            '''
          function createPlugin(host) {
            return {
              id: "a.plugin",
              onLoad() {
                var controller = { aborted: false, _listener: null };
                controller.abort = function() {
                  controller.aborted = true;
                  if (controller._listener) controller._listener();
                };
                var signal = {
                  get aborted() { return controller.aborted; },
                  addEventListener: function(type, fn) { controller._listener = fn; }
                };
                fetch("http://127.0.0.1:${server.port}/slow", { signal: signal })
                  .then(() => host.emit("result", "unexpected"))
                  .catch((e) => host.emit("result", "err:" + e.name));
                setTimeout(function() { controller.abort(); }, 100);
              }
            };
          }
        ''',
      );

      await requestReceived.future;

      // Plugin b makes a normal fetch.
      await manager.loadPlugin(
        id: 'b.plugin',
        manifest: testManifest('b.plugin'),
        settings: {},
        jsCode:
            '''
          function createPlugin(host) {
            return {
              id: "b.plugin",
              onLoad() {
                fetch("http://127.0.0.1:${server.port}/fast")
                  .then((r) => r.text())
                  .then((t) => host.emit("result", "ok:" + t))
                  .catch((e) => host.emit("result", "err:" + e.message));
              }
            };
          }
        ''',
      );

      final aResult = await results['a.plugin']!.future.timeout(
        const Duration(seconds: 5),
      );
      final bResult = await results['b.plugin']!.future.timeout(
        const Duration(seconds: 5),
      );

      expect(aResult, startsWith('err:AbortError'));
      expect(bResult, 'ok:ok');
    });
  });

  group('unsupported options', () {
    for (final opt in [
      'credentials',
      'referrerPolicy',
      'mode',
      'cache',
      'integrity',
    ]) {
      test('$opt rejects with TypeError', () async {
        final result = await runPlugin('''
          function createPlugin(host) {
            return {
              id: "fetch.plugin",
              onLoad() {
                var opts = {};
                opts["$opt"] = "something";
                fetch("http://127.0.0.1:1/x", opts)
                  .then(() => host.emit("result", "unexpected"))
                  .catch((e) => host.emit("result", "err:" + e.name + ":" + e.message));
              }
            };
          }
        ''');

        expect(result, startsWith('err:TypeError:'));
        expect(result, contains(opt));
        expect(result, contains('not supported'));
      });
    }
  });

  group('stale generation', () {
    test('stale-generation fetch completion remains isolated', () async {
      final holdResponse = Completer<void>();
      final requestReceived = Completer<void>();
      final server = await startServer((req) async {
        if (req.uri.path == '/stale') {
          requestReceived.complete();
          await holdResponse.future;
          req.response.write('stale-data');
        } else {
          req.response.write('fresh');
        }
      });
      addTearDown(() {
        if (!holdResponse.isCompleted) holdResponse.complete();
        server.close(force: true);
      });

      final gen2Result = Completer<String>();
      final sub = manager.emitStream.listen((e) {
        if (!gen2Result.isCompleted) {
          gen2Result.complete(e['payload'] as String);
        }
      });
      addTearDown(sub.cancel);

      // Gen 1: start a slow fetch.
      await manager.loadPlugin(
        id: 'fetch.plugin',
        manifest: testManifest('fetch.plugin'),
        settings: {},
        jsCode:
            '''
          function createPlugin(host) {
            return {
              id: "fetch.plugin",
              onLoad() {
                fetch("http://127.0.0.1:${server.port}/stale")
                  .then((r) => r.text())
                  .then((t) => host.emit("result", "gen1:" + t))
                  .catch((e) => host.emit("result", "gen1err:" + e.message));
              }
            };
          }
        ''',
      );
      await requestReceived.future;

      // Gen 2: reload with a fresh fetch.
      await manager.loadPlugin(
        id: 'fetch.plugin',
        manifest: testManifest('fetch.plugin'),
        settings: {},
        jsCode:
            '''
          function createPlugin(host) {
            return {
              id: "fetch.plugin",
              onLoad() {
                fetch("http://127.0.0.1:${server.port}/fresh")
                  .then((r) => r.text())
                  .then((t) => host.emit("result", "gen2:" + t))
                  .catch((e) => host.emit("result", "gen2err:" + e.message));
              }
            };
          }
        ''',
      );

      // Let the stale response complete.
      holdResponse.complete();

      final value = await gen2Result.future.timeout(const Duration(seconds: 5));
      expect(value, 'gen2:fresh');
      await pumpEventQueue();
      expect(manager.activePendingOpCount, 0);
    });
  });
}
