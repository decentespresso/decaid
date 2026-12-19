import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_js/javascriptcore/flutter_jscore.dart';
import 'package:flutter_js/javascriptcore/jscore_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

import 'plugin_test_helpers.dart';

const _pluginId = 'direct.plugin';
const _secondPluginId = 'direct.second.plugin';

final _quickJsEngineAvailable =
    Platform.environment['LIBQUICKJSC_PATH'] != null ||
    Platform.isAndroid ||
    Platform.isLinux ||
    Platform.isWindows;

Set<PluginPermissions> _machinePermissions() => const {
  PluginPermissions.eventsMachine,
  PluginPermissions.emit,
};

class _InstrumentedQuickJsRuntime extends QuickJsRuntime2 {
  final List<String> evaluated = [];
  final List<dynamic> callFunctions = [];
  final List<dynamic> callArguments = [];

  @override
  JsEvalResult evaluate(
    String command, {
    String? name,
    int? evalFlags,
    String? sourceUrl,
  }) {
    evaluated.add(command);
    return super.evaluate(
      command,
      name: name,
      evalFlags: evalFlags,
      sourceUrl: sourceUrl,
    );
  }

  @override
  JsEvalResult callFunction(dynamic fn, dynamic obj) {
    callFunctions.add(fn);
    callArguments.add(obj);
    return super.callFunction(fn, obj);
  }

  bool get evaluatedEventSource =>
      evaluated.any((code) => code.contains('__dispatchToPlugin'));
}

class _InstrumentedJscRuntime extends JavascriptCoreRuntime {
  _InstrumentedJscRuntime({
    this.failBindingEvaluate = false,
    this.failDirectCall = false,
  });

  final bool failBindingEvaluate;
  final bool failDirectCall;
  bool throwOnCall = false;
  final List<String> evaluated = [];
  final List<dynamic> callFunctions = [];
  final List<dynamic> callArguments = [];
  int pendingJobCalls = 0;
  int disposeCalls = 0;
  int protectedAtDispose = -1;
  int outstandingProtected = 0;

  @override
  JsEvalResult evaluate(String js, {String? sourceUrl}) {
    evaluated.add(js);
    if (failBindingEvaluate && js == 'globalThis.__dispatchToPlugin') {
      return JsEvalResult('ERROR: binding unavailable', null, isError: true);
    }
    return super.evaluate(js, sourceUrl: sourceUrl);
  }

  @override
  JsEvalResult callFunction(dynamic fn, dynamic obj) {
    callFunctions.add(fn);
    callArguments.add(obj);
    if (throwOnCall) throw StateError('native call failed');
    if (failDirectCall) {
      return JsEvalResult(
        'ERROR: direct invocation failed',
        null,
        isError: true,
      );
    }
    return super.callFunction(fn, obj);
  }

  @override
  int executePendingJob() {
    pendingJobCalls += 1;
    return super.executePendingJob();
  }

  @override
  void retainValue(Pointer pointer) {
    outstandingProtected += 1;
    super.retainValue(pointer);
  }

  @override
  void releaseValue(Pointer pointer) {
    outstandingProtected -= 1;
    super.releaseValue(pointer);
  }

  @override
  void dispose() {
    disposeCalls += 1;
    protectedAtDispose = protectedValueCount;
    super.dispose();
  }

  bool get evaluatedEventSource =>
      evaluated.any((code) => code.contains('__dispatchToPlugin'));
}

class _SimulatedQuickJsInvokable extends JSInvokable {
  _SimulatedQuickJsInvokable(this._runtime);

  final _SimulatedQuickJsRuntime _runtime;
  int destroyCalls = 0;

  @override
  dynamic invoke(List args, [dynamic thisVal]) =>
      _runtime._invokeDelegate(args.isEmpty ? null : args.first);

  @override
  void destroy() {
    destroyCalls += 1;
    _runtime.events.add('release');
  }
}

class _SimulatedQuickJsRuntime implements QuickJsRuntime2 {
  _SimulatedQuickJsRuntime(
    this._delegate, {
    this.failBinding = false,
    this.failCall = false,
  });

  final JavascriptRuntime _delegate;
  final bool failBinding;
  final bool failCall;
  final List<String> evaluated = [];
  final List<dynamic> callFunctions = [];
  final List<dynamic> callArguments = [];
  final List<_SimulatedQuickJsInvokable> invokables = [];
  final List<String> events = [];
  dynamic _binding;
  int pendingJobCalls = 0;
  int disposeCalls = 0;

  bool get evaluatedEventSource =>
      evaluated.any((code) => code.contains('__dispatchToPlugin'));

  @override
  JsEvalResult evaluate(
    String command, {
    String? name,
    int? evalFlags,
    String? sourceUrl,
  }) {
    if (command == 'globalThis.__dispatchToPlugin') {
      if (failBinding) {
        return JsEvalResult('ERROR: binding unavailable', null, isError: true);
      }
      final result = _delegate.evaluate(command, sourceUrl: sourceUrl);
      if (result.isError) return result;
      _binding = result.rawResult;
      final invokable = _SimulatedQuickJsInvokable(this);
      invokables.add(invokable);
      return JsEvalResult('function', invokable);
    }
    evaluated.add(command);
    return _delegate.evaluate(command, sourceUrl: sourceUrl);
  }

  @override
  JsEvalResult callFunction(dynamic fn, dynamic obj) {
    callFunctions.add(fn);
    callArguments.add(obj);
    if (failCall) {
      return JsEvalResult(
        'ERROR: direct invocation failed',
        null,
        isError: true,
      );
    }
    if (fn is _SimulatedQuickJsInvokable) {
      return fn.invoke([obj]);
    }
    return _delegate.callFunction(fn, obj);
  }

  JsEvalResult _invokeDelegate(dynamic event) {
    final raw = _binding;
    if (raw is JSInvokable) {
      return _delegate.callFunction(raw, event);
    }
    final runtime = _delegate as JavascriptCoreRuntime;
    final text = jsonEncode(event);
    final arg = JSValue.makeFromJSONString(runtime.context, text);
    if (arg.pointer == nullptr) {
      return JsEvalResult('ERROR: null argument', null, isError: true);
    }
    runtime.retainValue(arg.pointer);
    try {
      return runtime.callFunction(raw as Pointer, arg.pointer);
    } finally {
      runtime.releaseValue(arg.pointer);
    }
  }

  @override
  int executePendingJob() {
    pendingJobCalls += 1;
    _delegate.executePendingJob();
    return 0;
  }

  @override
  void dispose() {
    disposeCalls += 1;
    events.add('dispose');
    _delegate.dispose();
  }

  @override
  Future<JsEvalResult> evaluateAsync(String code, {String? sourceUrl}) =>
      _delegate.evaluateAsync(code, sourceUrl: sourceUrl);

  @override
  bool onMessage(
    String channelName,
    JavascriptMessageCallback fn, {
    Duration timeout = const Duration(seconds: 30),
  }) => _delegate.onMessage(channelName, fn, timeout: timeout);

  @override
  bool onMessageVoid(
    String channelName,
    FutureOr<void> Function(dynamic args) fn,
  ) => _delegate.onMessageVoid(channelName, fn);

  @override
  bool setupBridge(
    String channelName,
    JavascriptMessageCallback fn, {
    bool fireAndForget = false,
    Duration timeout = const Duration(seconds: 30),
  }) => _delegate.setupBridge(
    channelName,
    fn,
    fireAndForget: fireAndForget,
    timeout: timeout,
  );

  @override
  T? convertValue<T>(JsEvalResult jsValue) =>
      _delegate.convertValue<T>(jsValue);

  @override
  String jsonStringify(JsEvalResult jsValue) =>
      _delegate.jsonStringify(jsValue);

  @override
  String getEngineInstanceId() => _delegate.getEngineInstanceId();

  @override
  void initChannelFunctions() {}

  @override
  void setInspectable(bool inspectable) =>
      _delegate.setInspectable(inspectable);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DelegatingRuntime extends JavascriptRuntime {
  _DelegatingRuntime(this.delegate);

  final JavascriptRuntime delegate;

  @override
  JsEvalResult callFunction(dynamic fn, dynamic obj) =>
      delegate.callFunction(fn, obj);

  @override
  T? convertValue<T>(JsEvalResult jsValue) => delegate.convertValue<T>(jsValue);

  @override
  void dispose() => delegate.dispose();

  @override
  JsEvalResult evaluate(String code, {String? sourceUrl}) =>
      delegate.evaluate(code, sourceUrl: sourceUrl);

  @override
  Future<JsEvalResult> evaluateAsync(String code, {String? sourceUrl}) =>
      delegate.evaluateAsync(code, sourceUrl: sourceUrl);

  @override
  int executePendingJob() => delegate.executePendingJob();

  @override
  String getEngineInstanceId() => delegate.getEngineInstanceId();

  @override
  void initChannelFunctions() {}

  @override
  String jsonStringify(JsEvalResult jsValue) => delegate.jsonStringify(jsValue);

  @override
  bool setupBridge(
    String channelName,
    JavascriptMessageCallback fn, {
    bool fireAndForget = false,
    Duration timeout = const Duration(seconds: 30),
  }) => delegate.setupBridge(
    channelName,
    fn,
    fireAndForget: fireAndForget,
    timeout: timeout,
  );

  @override
  void setInspectable(bool inspectable) => delegate.setInspectable(inspectable);
}

class _Harness {
  _Harness({
    required JavascriptRuntime Function() createRuntime,
    void Function(String pluginId, JavascriptRuntime js)? debugPrepareRealm,
    bool allowInjectedDirect = true,
  }) : manager = PluginManager(
         kvStore: FakeKeyValueStoreService(),
         createJsRuntime: createRuntime,
         debugPrepareRealm: debugPrepareRealm,
         debugAllowInjectedRuntimeDirectStateUpdate: allowInjectedDirect,
       ) {
    subscription = manager.emitStream.listen(emits.add);
  }

  final PluginManager manager;
  final List<Map<String, dynamic>> emits = [];
  late final StreamSubscription<Map<String, dynamic>> subscription;
  bool _disposed = false;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await subscription.cancel();
    await manager.dispose();
  }

  Future<void> load(
    String id, {
    required String body,
    Set<PluginPermissions> permissions = const {
      PluginPermissions.eventsMachine,
      PluginPermissions.emit,
    },
  }) => manager.loadPlugin(
    id: id,
    manifest: testManifest(id, permissions: permissions),
    settings: const {},
    jsCode:
        '''
        function createPlugin(host) {
          return {
            id: "$id",
            $body
          };
        }
        ''',
  );

  List<Object?> emittedPayloads(String pluginId, String event) => [
    for (final emit in emits)
      if (emit['pluginId'] == pluginId && emit['event'] == event)
        emit['payload'],
  ];
}

List<LogRecord> _captureDispatchFailures() {
  final level = Logger.root.level;
  Logger.root.level = Level.FINE;
  final failures = <LogRecord>[];
  final subscription = Logger.root.onRecord
      .where(
        (r) =>
            r.loggerName == 'PluginManager' &&
            r.level == Level.FINE &&
            r.message.contains('Direct stateUpdate failed for $_pluginId'),
      )
      .listen(failures.add);
  addTearDown(() async {
    Logger.root.level = level;
    await subscription.cancel();
  });
  return failures;
}

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  MachineSnapshot machineSnapshot() => MachineSnapshot(
    timestamp: DateTime.utc(2026, 1, 2, 3, 4, 5, 678),
    state: const MachineStateSnapshot(
      state: MachineState.idle,
      substate: MachineSubstate.preparingForShot,
    ),
    flow: 1.25,
    pressure: 8.75,
    targetFlow: 2,
    targetPressure: 9,
    mixTemperature: 93,
    groupTemperature: 92.5,
    targetMixTemperature: 94,
    targetGroupTemperature: 93.5,
    profileFrame: 42,
    steamTemperature: 0,
  );

  group(
    'JavaScriptCore direct stateUpdate dispatch',
    () {
      setUp(() {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      });
      test('dispatches stateUpdate through a cached native callable without event source evaluation', () async {
        final runtimes = <_InstrumentedJscRuntime>[];
        final harness = _Harness(
          createRuntime: () {
            final runtime = _InstrumentedJscRuntime();
            runtimes.add(runtime);
            return runtime;
          },
        );
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload);
            }''',
        );
        final runtime = runtimes.single;
        expect(runtime.protectedValueCount, 1);

        final payload = <String, dynamic>{
          'timestamp': '2026-01-02T03:04:05.678Z',
          'state': {'state': 'idle', 'substate': 'preparingForShot'},
          'flow': 1.25,
          'pressure': 8.75,
          'profileFrame': 12,
          'steamTemperature': 0,
          'optional': null,
        };
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        runtime.callArguments.clear();

        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', payload);
        await pumpEventQueue();

        expect(runtime.callFunctions, hasLength(1));
        expect(runtime.evaluatedEventSource, isFalse);
        expect(runtime.protectedValueCount, 1);
        expect(harness.emittedPayloads(_pluginId, 'state'), [
          jsonDecode(jsonEncode(payload)),
        ]);
      });

      test('reuses one bound callable, drains jobs, and preserves ordered nested payloads', () async {
        final runtimes = <_InstrumentedJscRuntime>[];
        final harness = _Harness(
          createRuntime: () {
            final runtime = _InstrumentedJscRuntime();
            runtimes.add(runtime);
            return runtime;
          },
        );
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              globalThis.__events = globalThis.__events || [];
              globalThis.__json = globalThis.__json || [];
              globalThis.__jobs = globalThis.__jobs || [];
              globalThis.__sameObject = globalThis.__sameObject || (globalThis.__lastEvent === event);
              globalThis.__lastEvent = event;
              globalThis.__events.push(event.payload.seq);
              globalThis.__json.push(JSON.stringify(event.payload));
              Promise.resolve().then(() => {
                globalThis.__jobs.push(event.payload.seq);
              });
            }''',
        );
        final runtime = runtimes.single;
        runtime.evaluated.clear();
        runtime.callFunctions.clear();

        final payloads = <Map<String, dynamic>>[
          {
            'seq': 1,
            'nested': {
              'z': 1.5,
              'a': [true, 'x', 2],
            },
            'timestamp': '2026-01-02T03:04:05.678Z',
            'nullable': null,
          },
          {'seq': 2, 'nested': <String, dynamic>{}, 'timestamp': 't2'},
          {
            'seq': 3,
            'nested': {'n': 2.5},
            'timestamp': 't3',
          },
        ];
        for (final payload in payloads) {
          harness.manager.dispatchEvent(_pluginId, 'stateUpdate', payload);
          final seen = payloads.indexOf(payload) + 1;
          final state = jsonDecode(
            harness.manager
                .jsRealmOf(_pluginId)
                .evaluate(
                  'JSON.stringify([globalThis.__events, globalThis.__jobs, globalThis.__sameObject || false])',
                )
                .stringResult,
          ) as List<dynamic>;
          expect(state[0], [for (final p in payloads.take(seen)) p['seq']]);
          expect(state[1], [for (final p in payloads.take(seen)) p['seq']]);
          expect(state[2], isFalse);
        }

        expect(runtime.callFunctions, hasLength(3));
        expect(runtime.callFunctions.toSet(), hasLength(1));
        expect(runtime.evaluatedEventSource, isFalse);
        expect(runtime.protectedValueCount, 1);
        final observed = jsonDecode(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate('JSON.stringify(globalThis.__json)')
              .stringResult,
        ) as List<dynamic>;
        expect(observed, [for (final p in payloads) jsonEncode(p)]);
      });

      test('broadcast delivers independent event objects and preserves receiver semantics', () async {
        final runtimes = <_InstrumentedJscRuntime>[];
        final harness = _Harness(
          createRuntime: () {
            final runtime = _InstrumentedJscRuntime();
            runtimes.add(runtime);
            return runtime;
          },
        );
        addTearDown(harness.dispose);
        for (final id in [_pluginId, _secondPluginId]) {
          await harness.load(
            id,
            body:
                '''
              onEvent(event) {
                globalThis.__received = globalThis.__received || [];
                globalThis.__thisOk = this.id === "$id";
                globalThis.__received.push(event.payload.nested.value);
                event.payload.nested.value = 999;
              }''',
          );
        }
        for (final runtime in runtimes) {
          runtime.evaluated.clear();
          runtime.callFunctions.clear();
        }
        final payload = <String, dynamic>{
          'nested': {'value': 7},
          'timestamp': 't',
        };
        harness.manager.broadcastEvent('stateUpdate', payload);
        await pumpEventQueue();

        expect(runtimes, hasLength(2));
        for (var i = 0; i < runtimes.length; i++) {
          final id = i == 0 ? _pluginId : _secondPluginId;
          expect(runtimes[i].callFunctions, hasLength(1));
          expect(runtimes[i].evaluatedEventSource, isFalse);
          expect(
            jsonDecode(
              harness.manager
                  .jsRealmOf(id)
                  .evaluate(
                    'JSON.stringify([globalThis.__received, globalThis.__thisOk])',
                  )
                  .stringResult,
            ),
            [
              [7],
              true,
            ],
          );
        }
        expect((payload['nested'] as Map)['value'], 7);
      });

      test('withholds stateUpdate from a plugin without events.machine before any direct call', () async {
        final allowedRuntime = _InstrumentedJscRuntime();
        final deniedRuntime = _InstrumentedJscRuntime();
        final queue = [allowedRuntime, deniedRuntime];
        final harness = _Harness(createRuntime: () => queue.removeAt(0));
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              globalThis.__count = (globalThis.__count || 0) + 1;
            }''',
          permissions: _machinePermissions(),
        );
        await harness.load(
          _secondPluginId,
          body: '''
            onEvent(event) {
              globalThis.__count = (globalThis.__count || 0) + 1;
            }''',
          permissions: const {PluginPermissions.emit},
        );
        allowedRuntime.evaluated.clear();
        allowedRuntime.callFunctions.clear();
        deniedRuntime.evaluated.clear();
        deniedRuntime.callFunctions.clear();

        harness.manager.broadcastEvent('stateUpdate', {'x': 1});

        expect(allowedRuntime.callFunctions, hasLength(1));
        expect(deniedRuntime.callFunctions, isEmpty);
        expect(deniedRuntime.evaluatedEventSource, isFalse);
        expect(
          harness.manager
              .jsRealmOf(_secondPluginId)
              .evaluate('String(globalThis.__count || 0)')
              .stringResult,
          '0',
        );
        expect(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate('String(globalThis.__count || 0)')
              .stringResult,
          '1',
        );
      });

      test('releases handles across unload, reload, and disposal', () async {
        final runtimes = <_InstrumentedJscRuntime>[];
        final harness = _Harness(
          createRuntime: () {
            final runtime = _InstrumentedJscRuntime();
            runtimes.add(runtime);
            return runtime;
          },
        );
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
        );
        final first = runtimes.single;
        expect(first.protectedValueCount, 1);
        first.evaluated.clear();
        first.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 1});
        await pumpEventQueue();
        expect(first.callFunctions, hasLength(1));
        expect(harness.emittedPayloads(_pluginId, 'state'), [1]);

        await harness.manager.unloadPlugin(_pluginId);
        expect(first.disposeCalls, 1);
        expect(first.outstandingProtected, 0);
        expect(first.protectedAtDispose, 0);
        expect(harness.manager.liveRealmCount, 0);

        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
        );
        expect(runtimes, hasLength(2));
        final second = runtimes[1];
        expect(second.protectedValueCount, 1);
        first.callFunctions.clear();
        second.callFunctions.clear();
        second.evaluated.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 2});
        await pumpEventQueue();
        expect(first.callFunctions, isEmpty);
        expect(second.callFunctions, hasLength(1));
        expect(second.evaluatedEventSource, isFalse);
        expect(harness.emittedPayloads(_pluginId, 'state'), [1, 2]);

        await harness.dispose();
        expect(second.disposeCalls, 1);
        expect(second.outstandingProtected, 0);
        expect(second.protectedAtDispose, 0);
        expect(() {
          harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 3});
        }, throwsStateError);
      });

      test(
        'releases the cached callable when realm setup fails after binding',
        () async {
          final runtime = _InstrumentedJscRuntime();
          final harness = _Harness(
            createRuntime: () => runtime,
            debugPrepareRealm: (_, _) => throw StateError('prepare failed'),
          );
          addTearDown(harness.dispose);
          await expectLater(
            harness.load(
              _pluginId,
              body: '''
              onEvent(event) {}''',
            ),
            throwsStateError,
          );
          expect(runtime.disposeCalls, 1);
          expect(runtime.outstandingProtected, 0);
          expect(runtime.protectedAtDispose, 0);
        },
      );

      test(
        'binds the dispatcher on the default macOS production runtime',
        () async {
          final baselineRuntime =
              getJavascriptRuntime(xhr: false) as JavascriptCoreRuntime;
          final baselineProtected = baselineRuntime.protectedValueCount;
          baselineRuntime.dispose();
          final manager = PluginManager(kvStore: FakeKeyValueStoreService());
          addTearDown(manager.dispose);
          final emits = <Map<String, dynamic>>[];
          final subscription = manager.emitStream.listen(emits.add);
          addTearDown(subscription.cancel);
          await manager.loadPlugin(
            id: _pluginId,
            manifest: testManifest(
              _pluginId,
              permissions: _machinePermissions(),
            ),
            settings: const {},
            jsCode:
                '''
            function createPlugin(host) {
              return {
                id: "$_pluginId",
                onEvent(event) {
                  host.emit('state', event.payload);
                }
              };
            }
          ''',
          );
          final runtime = manager.jsRealmOf(_pluginId) as JavascriptCoreRuntime;
          expect(runtime.protectedValueCount, baselineProtected + 1);
          manager.dispatchEvent(_pluginId, 'stateUpdate', {
            'timestamp': '2026-01-02T03:04:05.678Z',
            'flow': 1.5,
            'nullable': null,
          });
          await pumpEventQueue();
          expect(
            [
              for (final emit in emits)
                if (emit['pluginId'] == _pluginId && emit['event'] == 'state')
                  emit['payload'],
            ],
            [
              {
                'timestamp': '2026-01-02T03:04:05.678Z',
                'flow': 1.5,
                'nullable': null,
              },
            ],
          );
        },
      );

      test(
        'dispatches a MachineSnapshot payload through the cached callable',
        () async {
          final runtimes = <_InstrumentedJscRuntime>[];
          final harness = _Harness(
            createRuntime: () {
              final runtime = _InstrumentedJscRuntime();
              runtimes.add(runtime);
              return runtime;
            },
          );
          addTearDown(harness.dispose);
          await harness.load(
            _pluginId,
            body: '''
            onEvent(event) {
              host.emit('state', event.payload);
            }''',
          );
          final runtime = runtimes.single;
          runtime.evaluated.clear();
          runtime.callFunctions.clear();
          final payload = machineSnapshot().toJson();
          harness.manager.dispatchEvent(_pluginId, 'stateUpdate', payload);
          await pumpEventQueue();
          expect(runtime.callFunctions, hasLength(1));
          expect(runtime.evaluatedEventSource, isFalse);
          expect(harness.emittedPayloads(_pluginId, 'state'), [
            jsonDecode(jsonEncode(payload)),
          ]);
        },
      );

      test('does not broaden non-finite payload values', () async {
        final runtime = _InstrumentedJscRuntime();
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {}''',
        );
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        expect(
          () => harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
            'value': double.nan,
          }),
          throwsA(isA<JsonUnsupportedObjectError>()),
        );
        expect(runtime.callFunctions, isEmpty);
      });

      test('retains evaluate for injected engines by default', () async {
        final runtime = _InstrumentedJscRuntime();
        final harness = _Harness(
          createRuntime: () => runtime,
          allowInjectedDirect: false,
        );
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
        );
        expect(runtime.protectedValueCount, 0);
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 12});
        await pumpEventQueue();
        expect(runtime.callFunctions, isEmpty);
        expect(runtime.evaluatedEventSource, isTrue);
        expect(harness.emittedPayloads(_pluginId, 'state'), [12]);
      });

      test('falls back to evaluate on an unsupported platform', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final runtime = _InstrumentedJscRuntime();
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
        );
        expect(runtime.protectedValueCount, 0);
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 4});
        await pumpEventQueue();
        expect(runtime.callFunctions, isEmpty);
        expect(runtime.evaluatedEventSource, isTrue);
        expect(harness.emittedPayloads(_pluginId, 'state'), [4]);
      });

      test('falls back to evaluate when the binding is unavailable', () async {
        final runtime = _InstrumentedJscRuntime(failBindingEvaluate: true);
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
        );
        expect(runtime.protectedValueCount, 0);
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 5});
        await pumpEventQueue();
        expect(runtime.callFunctions, isEmpty);
        expect(runtime.evaluatedEventSource, isTrue);
        expect(harness.emittedPayloads(_pluginId, 'state'), [5]);
      });

      test(
        'does not retry a failed direct invocation through evaluate',
        () async {
          final runtime = _InstrumentedJscRuntime(failDirectCall: true);
          final harness = _Harness(createRuntime: () => runtime);
          addTearDown(harness.dispose);
          await harness.load(
            _pluginId,
            body: '''
            onEvent(event) {
              globalThis.__count = (globalThis.__count || 0) + 1;
            }''',
          );
          runtime.evaluated.clear();
          runtime.callFunctions.clear();
          final failures = _captureDispatchFailures();
          harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 6});
          expect(failures, hasLength(1));
          expect(runtime.callFunctions, hasLength(1));
          expect(runtime.evaluatedEventSource, isFalse);
          expect(
            harness.manager
                .jsRealmOf(_pluginId)
                .evaluate('String(globalThis.__count || 0)')
                .stringResult,
            '0',
          );
          harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 7});
          expect(runtime.callFunctions, hasLength(2));
          expect(runtime.evaluatedEventSource, isFalse);
        },
      );

      test(
        'a thrown native call propagates once and releases the JSC argument',
        () async {
          final runtime = _InstrumentedJscRuntime();
          final harness = _Harness(createRuntime: () => runtime);
          addTearDown(harness.dispose);
          await harness.load(_pluginId, body: 'onEvent(event) {}');
          runtime.evaluated.clear();
          runtime.callFunctions.clear();
          final retained = runtime.outstandingProtected;
          harness.manager.dispatchMetricsEnabled = true;
          runtime.throwOnCall = true;
          expect(
            () => harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
              'value': 1,
            }),
            throwsStateError,
          );
          expect(runtime.callFunctions, hasLength(1));
          expect(runtime.evaluatedEventSource, isFalse);
          expect(runtime.outstandingProtected, retained);
          final snapshot = harness.manager.dispatchMetricsSnapshot();
          expect(snapshot['plugins'][_pluginId]['count'], 1);
          expect(snapshot['broadcast']['count'], 0);
        },
      );

      test('keeps non-state events on the evaluate path', () async {
        final runtime = _InstrumentedJscRuntime();
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          permissions: const {
            PluginPermissions.eventsWorkflow,
            PluginPermissions.emit,
            PluginPermissions.api,
          },
          body: '''
            onEvent(event) {
              globalThis.__eventName = event.name;
            },
            handleHttpRequest(event) {
              globalThis.__httpEndpoint = event.endpoint;
              return { status: 200, headers: {}, body: 'ok' };
            }''',
        );
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'workflowUpdated', {'rev': 1});
        expect(runtime.callFunctions, isEmpty);
        expect(runtime.evaluatedEventSource, isTrue);
        expect(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate('String(globalThis.__eventName)')
              .stringResult,
          'workflowUpdated',
        );

        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        final response = harness.manager.registerPendingHttp(
          _pluginId,
          'request-1',
        );
        harness.manager.dispatchEvent(_pluginId, 'httpRequest', {
          'requestId': 'request-1',
          'endpoint': 'ping',
          'method': 'GET',
          'headers': <String, String>{},
          'body': '',
        });
        final resolved = await response.timeout(const Duration(seconds: 2));
        expect(runtime.callFunctions, isEmpty);
        expect(
          runtime.evaluated.any(
            (code) => code.contains('__dispatchPluginHttp'),
          ),
          isTrue,
        );
        expect(resolved['body'], 'ok');
        expect(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate('String(globalThis.__httpEndpoint)')
              .stringResult,
          'ping',
        );
      });

      test(
        'rejects legacy-divergent __proto__ payload through fallback',
        () async {
          final runtime = _InstrumentedJscRuntime();
          final harness = _Harness(createRuntime: () => runtime);
          addTearDown(harness.dispose);
          await harness.load(
            _pluginId,
            body: '''
            onEvent(event) {
              globalThis.__ownProto = Object.prototype.hasOwnProperty.call(event.payload, '__proto__');
              globalThis.__inheritedX = event.payload.x;
            }''',
          );
          runtime.evaluated.clear();
          runtime.callFunctions.clear();
          harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
            '__proto__': {'x': 1},
          });
          expect(runtime.callFunctions, isEmpty);
          expect(runtime.evaluatedEventSource, isTrue);
          expect(
            harness.manager
                .jsRealmOf(_pluginId)
                .evaluate(
                  'JSON.stringify([globalThis.__ownProto, globalThis.__inheritedX])',
                )
                .stringResult,
            '[false,1]',
          );
        },
      );

      test('preserves plugin exceptions and continues dispatching', () async {
        final runtimes = <_InstrumentedJscRuntime>[];
        final harness = _Harness(
          createRuntime: () {
            final runtime = _InstrumentedJscRuntime();
            runtimes.add(runtime);
            return runtime;
          },
        );
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              if (event.payload.throw) throw new Error('boom');
              globalThis.__count = (globalThis.__count || 0) + 1;
            }''',
        );
        final runtime = runtimes.single;
        runtime.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
          'throw': true,
        });
        expect(() {
          harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
            'throw': false,
          });
        }, returnsNormally);
        expect(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate('String(globalThis.__count || 0)')
              .stringResult,
          '1',
        );
      });
    },
    skip: !Platform.isMacOS ? 'JavaScriptCore host engine unavailable' : false,
  );

  group('QuickJS actual engine direct stateUpdate dispatch', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });

    test(
      'dispatches through the cached callable and falls back for null payloads',
      () async {
        final runtime = _InstrumentedQuickJsRuntime()..enableHandlePromises();
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
              onEvent(event) {
                globalThis.__events = globalThis.__events || [];
                globalThis.__events.push(event.payload);
                host.emit('state', event.payload);
              }''',
        );
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        runtime.callArguments.clear();
        final payload = machineSnapshot().toJson();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', payload);
        await pumpEventQueue();
        expect(runtime.callFunctions, hasLength(1));
        expect(runtime.callArguments.single, {
          'name': 'stateUpdate',
          'payload': payload,
        });
        expect(runtime.evaluatedEventSource, isFalse);
        expect(harness.emittedPayloads(_pluginId, 'state'), [
          jsonDecode(jsonEncode(payload)),
        ]);

        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
          'nullable': null,
          'value': 14,
        });
        await pumpEventQueue();
        expect(runtime.callFunctions, isEmpty);
        expect(runtime.evaluatedEventSource, isTrue);
        expect(harness.emittedPayloads(_pluginId, 'state').last, {
          'nullable': null,
          'value': 14,
        });
      },
    );
  }, skip: !_quickJsEngineAvailable ? 'QuickJS engine unavailable' : false);

  group('QuickJS notification port', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });

    test(
      'closes the unused notification port on the default host-owned Android runtime',
      () async {
        final manager = PluginManager(kvStore: FakeKeyValueStoreService());
        addTearDown(manager.dispose);
        final emits = <Map<String, dynamic>>[];
        final asyncReply = Completer<Object?>();
        final subscription = manager.emitStream.listen((emit) {
          emits.add(emit);
          if (emit['event'] == 'asyncReply' && !asyncReply.isCompleted) {
            asyncReply.complete(emit['payload']);
          }
        });
        addTearDown(subscription.cancel);

        Future<void> loadPlugin() => manager.loadPlugin(
          id: _pluginId,
          manifest: testManifest(
            _pluginId,
            permissions: {
              ..._machinePermissions(),
              PluginPermissions.eventsWorkflow,
            },
          ),
          settings: const {},
          jsCode:
              '''
            function createPlugin(host) {
              return {
                id: "$_pluginId",
                onEvent(event) {
                  globalThis.__events = globalThis.__events || [];
                  globalThis.__jobs = globalThis.__jobs || [];
                  globalThis.__names = globalThis.__names || [];
                  globalThis.__names.push(event.name);
                  if (event.name === 'workflowUpdated') {
                    if (event.payload && event.payload.triggerAsync) {
                      setTimeout(() => host.emit('asyncReply', 7), 0);
                    }
                    return;
                  }
                  globalThis.__events.push(event.payload.seq);
                  Promise.resolve().then(
                    () => globalThis.__jobs.push(event.payload.seq)
                  );
                  host.emit('state', event.payload.seq);
                }
              };
            }
          ''',
        );

        await loadPlugin();
        final realm = manager.jsRealmOf(_pluginId);
        expect(realm, isA<QuickJsRuntime2>());
        final runtime = realm as QuickJsRuntime2;
        final notices = <dynamic>[];
        var portClosed = false;
        runtime.port.listen(notices.add, onDone: () => portClosed = true);
        await pumpEventQueue();
        notices.clear();

        for (final seq in [1, 2, 3]) {
          manager.dispatchEvent(_pluginId, 'stateUpdate', {'seq': seq});
        }
        manager.dispatchEvent(_pluginId, 'stateUpdate', {
          'seq': 4,
          'nullable': null,
        });
        manager.dispatchEvent(_pluginId, 'workflowUpdated', {'rev': 1});
        await pumpEventQueue();

        expect(notices, isEmpty);
        expect(portClosed, isTrue);
        expect(
          [
            for (final emit in emits)
              if (emit['event'] == 'state') emit['payload'],
          ],
          [1, 2, 3, 4],
        );
        expect(
          jsonDecode(
            runtime.evaluate('''
              JSON.stringify([
                globalThis.__events,
                globalThis.__jobs,
                globalThis.__names
              ])
            ''').stringResult,
          ),
          [
            [1, 2, 3, 4],
            [1, 2, 3, 4],
            [
              'stateUpdate',
              'stateUpdate',
              'stateUpdate',
              'stateUpdate',
              'workflowUpdated',
            ],
          ],
        );

        manager.dispatchEvent(_pluginId, 'workflowUpdated', {
          'triggerAsync': true,
        });
        expect(await asyncReply.future.timeout(const Duration(seconds: 5)), 7);
        await pumpEventQueue();
        expect(notices, isEmpty);

        await manager.unloadPlugin(_pluginId);
        expect(manager.liveRealmCount, 0);

        await loadPlugin();
        final reloaded = manager.jsRealmOf(_pluginId) as QuickJsRuntime2;
        final reloadedNotices = <dynamic>[];
        var reloadedClosed = false;
        reloaded.port.listen(
          reloadedNotices.add,
          onDone: () => reloadedClosed = true,
        );
        await pumpEventQueue();
        reloadedNotices.clear();
        manager.dispatchEvent(_pluginId, 'stateUpdate', {'seq': 9});
        await pumpEventQueue();
        expect(reloadedNotices, isEmpty);
        expect(reloadedClosed, isTrue);
        expect(
          [
            for (final emit in emits)
              if (emit['event'] == 'state') emit['payload'],
          ],
          [1, 2, 3, 4, 9],
        );

        await manager.dispose();
        expect(manager.liveRealmCount, 0);
      },
      skip: !Platform.isLinux && !Platform.isAndroid
          ? 'Default QuickJS factory requires Linux or Android here'
          : false,
    );

    test(
      'preserves the notification port of an externally owned QuickJS runtime',
      () async {
        final runtime = _InstrumentedQuickJsRuntime()..enableHandlePromises();
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
              onEvent(event) {
                globalThis.__seq = event.payload.seq;
                host.emit('state', event.payload.seq);
              }''',
        );
        final notices = <dynamic>[];
        var portClosed = false;
        runtime.port.listen(notices.add, onDone: () => portClosed = true);
        await pumpEventQueue();
        expect(portClosed, isFalse);
        notices.clear();
        runtime.evaluated.clear();
        runtime.callFunctions.clear();

        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'seq': 1});
        await pumpEventQueue();

        expect(runtime.callFunctions, hasLength(1));
        expect(runtime.evaluatedEventSource, isFalse);
        expect(harness.emittedPayloads(_pluginId, 'state'), [1]);
        expect(portClosed, isFalse);
        expect(notices, isNotEmpty);
      },
    );
  }, skip: !_quickJsEngineAvailable ? 'QuickJS engine unavailable' : false);

  group('QuickJS simulated direct stateUpdate dispatch', () {
    JavascriptRuntime createSimulated({
      bool failBinding = false,
      bool failCall = false,
    }) {
      final delegate = getJavascriptRuntime(xhr: false);
      return _SimulatedQuickJsRuntime(
        delegate,
        failBinding: failBinding,
        failCall: failCall,
      );
    }

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });

    test(
      'dispatches a MachineSnapshot event map through callFunction',
      () async {
        final runtime = createSimulated() as _SimulatedQuickJsRuntime;
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
          onEvent(event) {
            host.emit('state', event.payload);
          }''',
        );
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        runtime.callArguments.clear();
        final payload = machineSnapshot().toJson();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', payload);
        await pumpEventQueue();
        expect(runtime.callFunctions, hasLength(1));
        expect(runtime.callArguments.single, {
          'name': 'stateUpdate',
          'payload': payload,
        });
        expect(runtime.evaluatedEventSource, isFalse);
        expect(harness.emittedPayloads(_pluginId, 'state'), [
          jsonDecode(jsonEncode(payload)),
        ]);
      },
    );

    test('retains evaluate for non-finite numbers and typed arrays', () async {
      final runtime = createSimulated() as _SimulatedQuickJsRuntime;
      final harness = _Harness(createRuntime: () => runtime);
      addTearDown(harness.dispose);
      await harness.load(
        _pluginId,
        body: '''
          onEvent(event) {
            globalThis.__bytes = event.payload.bytes;
          }''',
      );
      runtime.evaluated.clear();
      runtime.callFunctions.clear();
      expect(
        () => harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
          'value': double.nan,
        }),
        throwsA(isA<JsonUnsupportedObjectError>()),
      );
      expect(runtime.callFunctions, isEmpty);

      runtime.evaluated.clear();
      harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
        'bytes': Uint8List.fromList([1, 2]),
      });
      expect(runtime.callFunctions, isEmpty);
      expect(runtime.evaluatedEventSource, isTrue);
      expect(
        harness.manager
            .jsRealmOf(_pluginId)
            .evaluate('JSON.stringify(globalThis.__bytes)')
            .stringResult,
        '[1,2]',
      );
    });

    test('retains evaluate for injected QuickJS engines by default', () async {
      final runtime = createSimulated() as _SimulatedQuickJsRuntime;
      final harness = _Harness(
        createRuntime: () => runtime,
        allowInjectedDirect: false,
      );
      addTearDown(harness.dispose);
      await harness.load(
        _pluginId,
        body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
      );
      expect(runtime.invokables, isEmpty);
      runtime.evaluated.clear();
      runtime.callFunctions.clear();
      harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 13});
      await pumpEventQueue();
      expect(runtime.callFunctions, isEmpty);
      expect(runtime.evaluatedEventSource, isTrue);
      expect(harness.emittedPayloads(_pluginId, 'state'), [13]);
    });

    test('passes an ordinary event map to callFunction without event source evaluation', () async {
      final runtime = createSimulated() as _SimulatedQuickJsRuntime;
      final harness = _Harness(createRuntime: () => runtime);
      addTearDown(harness.dispose);
      await harness.load(
        _pluginId,
        body: '''
            onEvent(event) {
              host.emit('state', event.payload);
            }''',
      );
      expect(runtime.invokables, hasLength(1));
      runtime.evaluated.clear();
      runtime.callFunctions.clear();
      runtime.callArguments.clear();

      final payload = <String, dynamic>{
        'timestamp': '2026-01-02T03:04:05.678Z',
        'state': {'state': 'idle', 'substate': 'idle'},
        'flow': 1.25,
        'pressure': 8.75,
        'profileFrame': 12,
      };
      harness.manager.dispatchEvent(_pluginId, 'stateUpdate', payload);
      await pumpEventQueue();

      expect(runtime.callFunctions, hasLength(1));
      expect(runtime.callArguments.single, {
        'name': 'stateUpdate',
        'payload': payload,
      });
      expect(runtime.evaluatedEventSource, isFalse);
      expect(harness.emittedPayloads(_pluginId, 'state'), [
        jsonDecode(jsonEncode(payload)),
      ]);
    });

    test('reuses one callable across repeated calls and drains pending jobs in order', () async {
      final runtime = createSimulated() as _SimulatedQuickJsRuntime;
      final harness = _Harness(createRuntime: () => runtime);
      addTearDown(harness.dispose);
      await harness.load(
        _pluginId,
        body: '''
            onEvent(event) {
              globalThis.__events = globalThis.__events || [];
              globalThis.__jobs = globalThis.__jobs || [];
              globalThis.__events.push(event.payload.seq);
              Promise.resolve().then(() => globalThis.__jobs.push(event.payload.seq));
            }''',
      );
      runtime.evaluated.clear();
      runtime.callFunctions.clear();
      for (final seq in [1, 2, 3]) {
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'seq': seq});
        final expected = [for (var i = 1; i <= seq; i++) i];
        expect(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate(
                'JSON.stringify([globalThis.__events, globalThis.__jobs])',
              )
              .stringResult,
          jsonEncode([expected, expected]),
        );
      }
      expect(runtime.callFunctions, hasLength(3));
      expect(runtime.callFunctions.toSet(), hasLength(1));
      expect(runtime.evaluatedEventSource, isFalse);
    });

    test('releases the cached callable on unload and partial setup', () async {
      final runtimes = <_SimulatedQuickJsRuntime>[];
      final harness = _Harness(
        createRuntime: () {
          final runtime = createSimulated() as _SimulatedQuickJsRuntime;
          runtimes.add(runtime);
          return runtime;
        },
      );
      addTearDown(harness.dispose);
      await harness.load(
        _pluginId,
        body: '''
            onEvent(event) {
              globalThis.__last = event.payload.value;
            }''',
      );
      final runtime = runtimes.single;
      expect(runtime.invokables.single.destroyCalls, 0);
      await harness.manager.unloadPlugin(_pluginId);
      expect(runtime.disposeCalls, 1);
      expect(runtime.invokables.single.destroyCalls, 1);
      expect(runtime.events, ['release', 'dispose']);
    });

    test(
      'releases the cached callable when realm setup fails after binding',
      () async {
        final runtime = createSimulated() as _SimulatedQuickJsRuntime;
        final harness = _Harness(
          createRuntime: () => runtime,
          debugPrepareRealm: (_, _) => throw StateError('prepare failed'),
        );
        addTearDown(harness.dispose);
        await expectLater(
          harness.load(
            _pluginId,
            body: '''
              onEvent(event) {}''',
          ),
          throwsStateError,
        );
        expect(runtime.invokables, hasLength(1));
        expect(runtime.invokables.single.destroyCalls, 1);
        expect(runtime.events, ['release', 'dispose']);
      },
    );

    test('falls back to evaluate when the binding is unavailable', () async {
      final runtime =
          createSimulated(failBinding: true) as _SimulatedQuickJsRuntime;
      final harness = _Harness(createRuntime: () => runtime);
      addTearDown(harness.dispose);
      await harness.load(
        _pluginId,
        body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
      );
      runtime.evaluated.clear();
      runtime.callFunctions.clear();
      harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 8});
      await pumpEventQueue();
      expect(runtime.callFunctions, isEmpty);
      expect(runtime.evaluatedEventSource, isTrue);
      expect(harness.emittedPayloads(_pluginId, 'state'), [8]);
    });

    test(
      'does not retry a failed direct invocation through evaluate',
      () async {
        final runtime =
            createSimulated(failCall: true) as _SimulatedQuickJsRuntime;
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              globalThis.__count = (globalThis.__count || 0) + 1;
            }''',
        );
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        final failures = _captureDispatchFailures();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 9});
        expect(failures, hasLength(1));
        expect(failures.single.message, isNot(contains('ERROR:')));
        expect(runtime.callFunctions, hasLength(1));
        expect(runtime.evaluatedEventSource, isFalse);
        expect(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate('String(globalThis.__count || 0)')
              .stringResult,
          '0',
        );
      },
    );

    test('uses the evaluate path for payloads QuickJS maps cannot represent faithfully', () async {
      final runtime = createSimulated() as _SimulatedQuickJsRuntime;
      final harness = _Harness(createRuntime: () => runtime);
      addTearDown(harness.dispose);
      await harness.load(
        _pluginId,
        body: '''
            onEvent(event) {
              globalThis.__snapshot = globalThis.__snapshot || [];
              globalThis.__snapshot.push({
                hasNull: Object.prototype.hasOwnProperty.call(event.payload, 'nullable'),
                nullableIsNull: event.payload.nullable === null,
                ownProto: Object.prototype.hasOwnProperty.call(event.payload, '__proto__'),
                protoX: event.payload.x === undefined ? 'undefined' : event.payload.x,
                sameAlias: event.payload.left !== undefined && event.payload.left === event.payload.right,
                left: event.payload.left ? event.payload.left.value : null,
                right: event.payload.right ? event.payload.right.value : null
              });
            }''',
      );
      runtime.evaluated.clear();
      runtime.callFunctions.clear();

      harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
        'nullable': null,
      });
      expect(runtime.callFunctions, isEmpty);
      expect(runtime.evaluatedEventSource, isTrue);

      runtime.evaluated.clear();
      harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
        '__proto__': {'x': 3},
      });
      expect(runtime.callFunctions, isEmpty);
      expect(runtime.evaluatedEventSource, isTrue);

      runtime.evaluated.clear();
      final shared = <String, dynamic>{'value': 4};
      harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
        'left': shared,
        'right': shared,
      });
      expect(runtime.callFunctions, isEmpty);
      expect(runtime.evaluatedEventSource, isTrue);

      expect(
        jsonDecode(
          harness.manager
              .jsRealmOf(_pluginId)
              .evaluate('JSON.stringify(globalThis.__snapshot)')
              .stringResult,
        ),
        [
          {
            'hasNull': true,
            'nullableIsNull': true,
            'ownProto': false,
            'protoX': 'undefined',
            'sameAlias': false,
            'left': null,
            'right': null,
          },
          {
            'hasNull': false,
            'nullableIsNull': false,
            'ownProto': false,
            'protoX': 3,
            'sameAlias': false,
            'left': null,
            'right': null,
          },
          {
            'hasNull': false,
            'nullableIsNull': false,
            'ownProto': false,
            'protoX': 'undefined',
            'sameAlias': false,
            'left': 4,
            'right': 4,
          },
        ],
      );
    });

    test(
      'retains evaluate for unsupported platforms and injected engine wrappers',
      () async {
        final runtime = createSimulated() as _SimulatedQuickJsRuntime;
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final harness = _Harness(createRuntime: () => runtime);
        addTearDown(harness.dispose);
        await harness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
        );
        expect(runtime.invokables, isEmpty);
        runtime.evaluated.clear();
        runtime.callFunctions.clear();
        harness.manager.dispatchEvent(_pluginId, 'stateUpdate', {'value': 10});
        await pumpEventQueue();
        expect(runtime.callFunctions, isEmpty);
        expect(runtime.evaluatedEventSource, isTrue);
        expect(harness.emittedPayloads(_pluginId, 'state'), [10]);
        await harness.dispose();

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final wrapped = _DelegatingRuntime(getJavascriptRuntime(xhr: false));
        final wrappedHarness = _Harness(createRuntime: () => wrapped);
        addTearDown(wrappedHarness.dispose);
        await wrappedHarness.load(
          _pluginId,
          body: '''
            onEvent(event) {
              host.emit('state', event.payload.value);
            }''',
        );
        wrappedHarness.manager.dispatchEvent(_pluginId, 'stateUpdate', {
          'value': 11,
        });
        await pumpEventQueue();
        expect(wrappedHarness.emittedPayloads(_pluginId, 'state'), [11]);
      },
    );
  });
}
