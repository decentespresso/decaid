import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/services/app_events_service.dart';
import 'package:reaprime/src/services/webserver/api_listener.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

final _uuidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

final _catalogue = {
  AppEventNames.workflowSnapshot,
  AppEventNames.workflowUpdated,
  AppEventNames.webuiServerReady,
  AppEventNames.webuiServerStopped,
};

final class _Subscriber {
  _Subscriber._(this._socket) {
    _subscription = _socket.listen(_onFrame, onDone: _onDone, onError: (_) {});
  }

  static Future<_Subscriber> open(Uri uri) async =>
      _Subscriber._(await WebSocket.connect(uri.toString()));

  final WebSocket _socket;
  final List<Map<String, dynamic>> _frames = [];
  final List<Completer<void>> _waiters = [];
  final Completer<void> _closedSignal = Completer<void>();
  late final StreamSubscription<dynamic> _subscription;
  bool _closed = false;

  void _onFrame(dynamic frame) {
    _frames.add(jsonDecode(frame as String) as Map<String, dynamic>);
    _pump();
  }

  void _onDone() {
    _closed = true;
    if (!_closedSignal.isCompleted) _closedSignal.complete();
    _pump();
  }

  void _pump() {
    for (final waiter in List<Completer<void>>.of(_waiters)) {
      if (_frames.isEmpty && !_closed) break;
      _waiters.remove(waiter);
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<Map<String, dynamic>> next() async {
    while (_frames.isEmpty) {
      if (_closed) throw StateError('socket closed before a frame arrived');
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future.timeout(const Duration(seconds: 5));
    }
    return _frames.removeAt(0);
  }

  Future<Map<String, dynamic>?> nextWithin(Duration timeout) async {
    if (_frames.isEmpty && !_closed) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      final arrived = await waiter.future
          .then((_) => true)
          .timeout(timeout, onTimeout: () => false);
      if (!arrived) {
        _waiters.remove(waiter);
        return null;
      }
    }
    return _frames.isEmpty ? null : _frames.removeAt(0);
  }

  Future<bool> closedWithin(Duration timeout) => _closedSignal.future
      .then((_) => true)
      .timeout(timeout, onTimeout: () => false);

  Future<void> close() async {
    await _socket.close();
    await _subscription.cancel();
  }
}

final class _RecordingSink implements WebSocketSink {
  _RecordingSink({required this.throwOnAdd});

  final int throwOnAdd;
  final List<String> frames = [];
  final Completer<void> _done = Completer<void>();
  int addCount = 0;
  int closeCount = 0;

  @override
  void add(dynamic data) {
    addCount++;
    if (addCount >= throwOnAdd) throw StateError('socket write failed');
    frames.add(data as String);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) async {
    await for (final frame in stream) {
      add(frame);
    }
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    closeCount++;
    if (!_done.isCompleted) _done.complete();
    return _done.future;
  }

  @override
  Future<void> get done => _done.future;
}

final class _RecordingInboundStream extends Stream<dynamic> {
  _RecordingInboundStream({this.consumptionTarget = 0}) {
    _controller = StreamController<dynamic>(
      onListen: () => listenCount++,
      onCancel: () => cancelCount++,
    );
  }

  final int consumptionTarget;
  final Completer<void> _consumed = Completer<void>();
  late final StreamController<dynamic> _controller;
  int listenCount = 0;
  int cancelCount = 0;
  int consumedCount = 0;

  Future<void> get consumedFrames => _consumed.future;

  void addFrame(String frame) => _controller.add(frame);

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _controller.stream.listen(
    onData == null
        ? null
        : (dynamic event) {
            onData(event);
            consumedCount++;
            if (!_consumed.isCompleted && consumedCount >= consumptionTarget) {
              _consumed.complete();
            }
          },
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}

final class _FakeChannel implements WebSocketChannel {
  _FakeChannel({required int throwOnAdd, int inboundConsumptionTarget = 0})
    : sink = _RecordingSink(throwOnAdd: throwOnAdd),
      inbound = _RecordingInboundStream(
        consumptionTarget: inboundConsumptionTarget,
      );

  final _RecordingInboundStream inbound;

  @override
  final _RecordingSink sink;

  @override
  Stream<dynamic> get stream => inbound;

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Future<void> get ready => Future<void>.value();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} is not faked');
}

void main() {
  late WorkflowController controller;
  late AppEventsService events;
  late AppEventsHandler handler;
  late ApiListener api;

  Uri eventsUri() =>
      Uri.parse('ws://127.0.0.1:${api.port}${AppEventsHandler.path}');

  setUp(() async {
    controller = WorkflowController();
    events = AppEventsService();
    handler = AppEventsHandler(controller: controller, events: events);
    final app = createApiRouter();
    handler.addRoutes(app);
    api = ApiListener(
      handler: buildWebServerHandler(
        app.call,
        browserOrigins: ExtensionManagementBrowserOrigins(
          apiListenerPort: () => api.port,
          pagePorts: () => const {},
          deviceAddresses: () async => const {},
        ),
      ),
      port: 0,
      onStopped: handler.dispose,
    );
    await api.start();
  });

  tearDown(() async {
    await api.stop();
    controller.dispose();
  });

  test('a new subscription receives the complete current workflow', () async {
    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'first'));

    final subscriber = await _Subscriber.open(eventsUri());
    addTearDown(subscriber.close);
    final frame = await subscriber.next();

    expect(frame['version'], AppEventsService.envelopeVersion);
    expect(frame['event'], AppEventNames.workflowSnapshot);
    expect(_uuidPattern.hasMatch(frame['id'] as String), isTrue);
    expect(DateTime.parse(frame['timestamp'] as String).isUtc, isTrue);
    final data = frame['data'] as Map<String, dynamic>;
    expect(data['revision'], controller.revision);
    expect(
      data['workflow'],
      jsonDecode(jsonEncode(controller.currentWorkflow.toJson())),
    );
  });

  test('both subscribers share one live occurrence id and payload', () async {
    final first = await _Subscriber.open(eventsUri());
    final second = await _Subscriber.open(eventsUri());
    addTearDown(first.close);
    addTearDown(second.close);
    await first.next();
    await second.next();

    controller.updateWorkflow(name: 'shared');

    final firstEvent = await first.next();
    final secondEvent = await second.next();
    expect(firstEvent['event'], AppEventNames.workflowUpdated);
    expect(secondEvent['event'], AppEventNames.workflowUpdated);
    expect(firstEvent['id'], secondEvent['id']);
    expect(firstEvent['timestamp'], secondEvent['timestamp']);
    expect(firstEvent['data'], secondEvent['data']);
    expect(_catalogue, contains(firstEvent['event']));
  });

  test('a reconnect gets a snapshot, not the events it missed', () async {
    final first = await _Subscriber.open(eventsUri());
    await first.next();
    controller.updateWorkflow(name: 'missed');
    final missed = await first.next();
    expect(missed['data']['revision'], 1);
    await first.close();

    controller.updateWorkflow(name: 'current');
    final second = await _Subscriber.open(eventsUri());
    addTearDown(second.close);
    final snapshot = await second.next();
    expect(snapshot['event'], AppEventNames.workflowSnapshot);
    expect(snapshot['data']['revision'], controller.revision);
    expect(snapshot['data']['workflow']['name'], 'current');
    expect(
      await second.nextWithin(const Duration(milliseconds: 250)),
      isNull,
      reason: 'historical events must not be replayed to a new subscription',
    );
  });

  test('committed revisions arrive in order without mispairing', () async {
    final subscriber = await _Subscriber.open(eventsUri());
    addTearDown(subscriber.close);
    await subscriber.next();

    controller.addCommitListener((commit) {
      if (commit.revision == 1) controller.updateWorkflow(name: 'reentrant');
    });
    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'rest'));
    controller.updateWorkflow(name: 'native');
    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'plugin'));

    final revisions = <int>[];
    final names = <Object?>[];
    for (var index = 0; index < 4; index++) {
      final frame = await subscriber.next();
      expect(frame['event'], AppEventNames.workflowUpdated);
      final data = frame['data'] as Map<String, dynamic>;
      revisions.add(data['revision'] as int);
      names.add(data['workflow']['name']);
    }

    expect(revisions, [1, 2, 3, 4]);
    expect(names, ['rest', 'reentrant', 'native', 'plugin']);
  });

  test('a reentrant change listener keeps live frames paired', () async {
    final subscriber = await _Subscriber.open(eventsUri());
    addTearDown(subscriber.close);
    await subscriber.next();

    var mutated = false;
    controller.addListener(() {
      if (mutated) return;
      mutated = true;
      controller.updateWorkflow(name: 'change-listener');
    });
    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'rest'));

    final first = await subscriber.next();
    final second = await subscriber.next();
    expect(first['data']['revision'], 1);
    expect(first['data']['workflow']['name'], 'rest');
    expect(second['data']['revision'], 2);
    expect(second['data']['workflow']['name'], 'change-listener');
  });

  test('inbound frames do not mutate workflow state', () async {
    final subscriber = await _Subscriber.open(eventsUri());
    addTearDown(subscriber.close);
    await subscriber.next();
    final revision = controller.revision;
    final workflow = controller.currentWorkflow.toJson();

    subscriber._socket.add(
      '{"event":"workflow.updated","data":{"revision":99}}',
    );
    subscriber._socket.add('{"name":"hijacked","revision":99}');
    subscriber._socket.add('not json at all');

    expect(
      await subscriber.nextWithin(const Duration(milliseconds: 250)),
      isNull,
    );
    expect(controller.revision, revision);
    expect(controller.currentWorkflow.toJson(), workflow);
  });

  test('inbound frames are consumed without changing state', () async {
    final channel = _FakeChannel(throwOnAdd: 9999, inboundConsumptionTarget: 3);

    handler.handleConnection(channel, null);
    expect(channel.inbound.listenCount, 1);
    expect(events.subscriberCount, 1);
    final revision = controller.revision;
    final workflow = controller.currentWorkflow.toJson();

    channel.inbound.addFrame(
      '{"event":"workflow.updated","data":{"revision":99}}',
    );
    channel.inbound.addFrame('{"name":"hijacked","revision":99}');
    channel.inbound.addFrame('not json at all');

    await channel.inbound.consumedFrames.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('the handler never consumed the inbound frames'),
    );

    expect(channel.inbound.consumedCount, 3);
    expect(
      channel.sink.frames,
      hasLength(1),
      reason: 'inbound frames must not be answered or published',
    );
    expect(
      (jsonDecode(channel.sink.frames.single) as Map<String, dynamic>)['event'],
      AppEventNames.workflowSnapshot,
    );
    expect(controller.revision, revision);
    expect(controller.currentWorkflow.toJson(), workflow);
  });

  test('a disconnect releases its subscription', () async {
    final subscriber = await _Subscriber.open(eventsUri());
    await subscriber.next();
    expect(events.subscriberCount, 1);

    final detached = Completer<void>();
    handler.onDetached = () {
      if (!detached.isCompleted) detached.complete();
    };
    addTearDown(() => handler.onDetached = null);

    await subscriber.close();
    await detached.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('the server never detached the closed socket'),
    );

    expect(events.subscriberCount, 0);
    expect(events.hasSubscribers, isFalse);
    controller.updateWorkflow(name: 'nobody listens');
    expect(events.subscriberCount, 0);
  });

  test('handler disposal closes live sockets and stops dispatch', () async {
    final subscriber = await _Subscriber.open(eventsUri());
    await subscriber.next();
    expect(events.subscriberCount, 1);
    expect(
      await subscriber.closedWithin(const Duration(milliseconds: 100)),
      isFalse,
      reason: 'the open socket stays open until disposal',
    );

    handler.dispose();

    expect(events.subscriberCount, 0);
    expect(
      await subscriber.nextWithin(const Duration(milliseconds: 250)),
      isNull,
    );
    expect(
      await subscriber.closedWithin(const Duration(seconds: 2)),
      isTrue,
      reason: 'disposal must close the live socket, not only stop dispatch',
    );
    expect(
      () => handler.dispose(),
      returnsNormally,
      reason: 'disposal is idempotent',
    );
  });

  test('a disposed handler stops observing committed revisions', () {
    final frames = <String>[];
    final detach = events.subscribe(frames.add);
    addTearDown(detach);

    controller.updateWorkflow(name: 'observed');
    expect(frames, hasLength(1));

    handler.dispose();
    controller.updateWorkflow(name: 'after disposal');

    expect(
      frames,
      hasLength(1),
      reason: 'disposal must detach the workflow commit listener',
    );
  });

  test('a permanent stop releases its subscriptions', () async {
    final subscriber = await _Subscriber.open(eventsUri());
    await subscriber.next();
    expect(events.subscriberCount, 1);
    expect(
      await subscriber.closedWithin(const Duration(milliseconds: 100)),
      isFalse,
      reason: 'the open socket stays open until the stop',
    );

    await api.stop();

    expect(events.subscriberCount, 0);
    expect(
      await subscriber.closedWithin(const Duration(seconds: 2)),
      isTrue,
      reason: 'a permanent stop must close the live socket',
    );
    expect(
      () => controller.updateWorkflow(name: 'after shutdown'),
      returnsNormally,
    );
  });

  test('a failed initial snapshot write installs no inbound subscription', () {
    final channel = _FakeChannel(throwOnAdd: 1);

    handler.handleConnection(channel, null);

    expect(channel.sink.addCount, 1);
    expect(
      channel.inbound.listenCount,
      0,
      reason: 'a torn-down connection must not install an inbound listener',
    );
    expect(channel.inbound.cancelCount, 0);
    expect(channel.sink.closeCount, 1);
    expect(events.subscriberCount, 0);

    controller.updateWorkflow(name: 'after the failed write');
    expect(channel.sink.addCount, 1);
    expect(events.subscriberCount, 0);
    expect(() => handler.dispose(), returnsNormally);
    expect(() => handler.dispose(), returnsNormally);
    expect(channel.sink.closeCount, 1);
  });

  test('a failed later publish cancels the live inbound subscription', () {
    final channel = _FakeChannel(throwOnAdd: 2);

    handler.handleConnection(channel, null);
    expect(channel.inbound.listenCount, 1);
    expect(channel.sink.frames, hasLength(1));
    expect(
      (jsonDecode(channel.sink.frames.single) as Map<String, dynamic>)['event'],
      AppEventNames.workflowSnapshot,
    );
    expect(events.subscriberCount, 1);

    controller.updateWorkflow(name: 'triggers a failed write');

    expect(channel.sink.addCount, 2);
    expect(channel.inbound.cancelCount, 1);
    expect(events.subscriberCount, 0);
    expect(channel.sink.closeCount, 1);
    expect(() => handler.dispose(), returnsNormally);
  });

  test(
    'the channel keeps websocket admission limits and releases them',
    () async {
      // real-time-test: the process-shared default gate uses a real Stopwatch, so virtual nowMs cannot expire its one-second upgrade window
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      final sockets = <WebSocket>[];
      addTearDown(() async {
        for (final socket in sockets) {
          await socket.close();
        }
      });

      Object? rejection;
      for (var index = 0; index < 40; index++) {
        try {
          sockets.add(await WebSocket.connect(eventsUri().toString()));
        } catch (error) {
          rejection = error;
          break;
        }
      }

      expect(rejection, isNotNull);
      expect(
        rejection.toString(),
        anyOf(contains('429'), contains('503')),
        reason: 'the channel keeps the shared websocket admission policy',
      );
      expect(sockets.length, lessThanOrEqualTo(32));

      for (final socket in sockets) {
        await socket.close();
      }
      sockets.clear();
      controller.updateWorkflow(name: 'after the packed sockets');
      // real-time-test: default-route readmission waits for real socket close processing and expiry of the shared real-Stopwatch window; virtual nowMs cannot advance it
      await Future<void>.delayed(const Duration(milliseconds: 1300));

      final subscriber = await _Subscriber.open(eventsUri());
      addTearDown(subscriber.close);
      final frame = await subscriber.next();
      expect(frame['event'], AppEventNames.workflowSnapshot);
      expect(frame['data']['revision'], controller.revision);
      expect(frame['data']['workflow']['name'], 'after the packed sockets');
    },
  );
}
