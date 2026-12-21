import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/plugins/plugin_ble_session.dart';

import '../helpers/completing_cancel_stream.dart';

class SessionTransport extends BLETransport {
  @override
  String get id => 'physical';
  @override
  String get name => 'Test';
  @override
  Stream<ConnectionState> get connectionState => CompletingCancelStream(states);
  final states = StreamController<ConnectionState>.broadcast(sync: true);
  final Map<String, void Function(Uint8List)> callbacks = {};
  final List<(String, String, bool)> writes = [];
  final List<String> unsubscribed = [];
  final List<String> operations = [];
  List<String> services = ['0ffe'];
  Object? discoveryError;
  Completer<void>? discoveryBlocker;
  int discoverServicesCalls = 0;
  int disconnectConfirmedCalls = 0;
  Completer<void>? nativeTeardown;
  Completer<void>? writeCompletion;
  bool disposed = false;
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<void> disconnectConfirmed() async {
    disconnectConfirmedCalls++;
    await nativeTeardown?.future;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    unawaited(states.close());
  }

  @override
  Future<ConnectionState> getConnectionState() async =>
      ConnectionState.connected;
  @override
  Future<List<String>> discoverServices() async {
    discoverServicesCalls++;
    operations.add('discoverServices');
    await discoveryBlocker?.future;
    if (discoveryError != null) throw discoveryError!;
    return services;
  }

  @override
  Future<void> setTransportPriority(bool prioritized) async {}
  @override
  Future<Uint8List> read(
    String service,
    String characteristic, {
    Duration? timeout,
  }) async {
    operations.add('read:$service:$characteristic');
    return Uint8List.fromList([1]);
  }

  @override
  Future<void> write(
    String service,
    String characteristic,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    operations.add('write:$service:$characteristic:$withResponse');
    writes.add((service, characteristic, withResponse));
    await writeCompletion?.future;
  }

  @override
  Future<void> subscribe(
    String service,
    String characteristic,
    void Function(Uint8List) callback,
  ) async {
    operations.add('subscribe:$service:$characteristic');
    callbacks[characteristic] = callback;
    callback(Uint8List.fromList([7]));
  }

  @override
  Future<void> unsubscribe(String service, String characteristic) async {
    operations.add('unsubscribe:$service:$characteristic');
    unsubscribed.add(characteristic);
    callbacks.remove(characteristic);
  }
}

const gattArgs = {'service': '0ffe', 'characteristic': 'ff11', 'data': 'AQ=='};
const protectedServiceVariants = [
  'a000',
  'A000',
  '0000a000',
  '0000A000',
  '0000a000-0000-1000-8000-00805f9b34fb',
  '0000A000-0000-1000-8000-00805F9B34FB',
  '0000a000-0000-1000-8000-00805f9B34Fb',
];
const validServiceUuid = '00000ffe-0000-1000-8000-00805f9b34fb';

void main() {
  test('normalizes UUIDs, preserves acknowledgement, and rejects foreign authority', () async {
    final transport = SessionTransport();
    final session = PluginBleSession(
      transport: transport,
      authorized: () => true,
      runtimeAlive: () => true,
    );
    await session.connect();
    await expectLater(
      session.call('foreign', 'write', gattArgs),
      throwsA(isA<PluginBleException>()),
    );
    expect(transport.writes, isEmpty);
    await session.call(session.id, 'write', {
      ...gattArgs,
      'withResponse': true,
    });
    expect(transport.writes.single, (
      '00000ffe-0000-1000-8000-00805f9b34fb',
      '0000ff11-0000-1000-8000-00805f9b34fb',
      true,
    ));
    expect(await session.call(session.id, 'read', gattArgs), 'AQ==');
    expect(await session.call(session.id, 'discoverServices', {}), [
      '00000ffe-0000-1000-8000-00805f9b34fb',
    ]);
    await session.retire();
    await session.closed;
  });

  test(
    'host verification runs before plugin authority and reuses inventory',
    () async {
      final transport = SessionTransport();
      final discovery = Completer<void>();
      transport.discoveryBlocker = discovery;
      final session = PluginBleSession(
        transport: transport,
        authorized: () => true,
        runtimeAlive: () => true,
      );
      Object? connectError;
      var settled = false;
      final connecting = session.connect().then<void>(
        (_) {
          settled = true;
        },
        onError: (Object error) {
          settled = true;
          connectError = error;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        transport.discoverServicesCalls,
        1,
        reason: 'HOST_VERIFICATION_BEFORE_AUTHORITY',
      );
      expect(session.state, PluginBleSessionState.connecting);
      await expectLater(
        session.call(session.id, 'read', gattArgs),
        throwsA(isA<PluginBleException>()),
        reason: 'HOST_VERIFICATION_BEFORE_AUTHORITY',
      );
      expect(transport.operations, [
        'discoverServices',
      ], reason: 'HOST_VERIFICATION_BEFORE_AUTHORITY');
      expect(settled, isFalse, reason: 'HOST_VERIFICATION_BEFORE_AUTHORITY');

      discovery.complete();
      await connecting;
      expect(connectError, isNull);
      expect(session.state, PluginBleSessionState.initializing);
      expect(await session.call(session.id, 'discoverServices', {}), [
        validServiceUuid,
      ], reason: 'PLUGIN_VERIFIED_INVENTORY_NORMALIZED');
      await session.call(session.id, 'discoverServices', {});
      expect(
        transport.discoverServicesCalls,
        1,
        reason: 'PLUGIN_VERIFIED_INVENTORY_REUSED',
      );
      await session.retire();
      await session.closed;
    },
  );

  test(
    'host verification rejects protected machine inventory variants',
    () async {
      for (final service in protectedServiceVariants) {
        for (final inventory in [
          [service],
          ['0ffe', service],
        ]) {
          final transport = SessionTransport()..services = inventory;
          final session = PluginBleSession(
            transport: transport,
            authorized: () => true,
            runtimeAlive: () => true,
          );
          await expectLater(
            session.connect(),
            throwsA(isA<PluginBleException>()),
            reason: 'HOST_VERIFICATION_A000_REJECTED $inventory',
          );
          expect(
            session.state,
            isNot(PluginBleSessionState.initializing),
            reason: 'HOST_VERIFICATION_A000_REJECTED $inventory',
          );
          await session.closed;
          expect(
            transport.operations.where((op) => op != 'discoverServices'),
            isEmpty,
            reason: 'HOST_VERIFICATION_A000_REJECTED $inventory',
          );
          expect(
            transport.disposed,
            isTrue,
            reason: 'HOST_VERIFICATION_A000_REJECTED $inventory',
          );
        }
      }
    },
  );

  test(
    'host verification rejects empty generic malformed and failed discovery',
    () async {
      final cases = <(String, void Function(SessionTransport))>[
        ('empty', (transport) => transport.services = []),
        ('gap', (transport) => transport.services = ['1800']),
        ('gatt', (transport) => transport.services = ['1801']),
        (
          'generic-only',
          (transport) {
            transport.services = ['1800', '1801'];
          },
        ),
        (
          'malformed',
          (transport) {
            transport.services = ['0ffe', 'not-a-uuid'];
          },
        ),
        (
          'failure',
          (transport) {
            transport.discoveryError = StateError('discovery failed');
          },
        ),
      ];
      for (final (label, configure) in cases) {
        final transport = SessionTransport();
        configure(transport);
        final session = PluginBleSession(
          transport: transport,
          authorized: () => true,
          runtimeAlive: () => true,
        );
        await expectLater(
          session.connect(),
          throwsA(anything),
          reason: 'HOST_VERIFICATION_INSUFFICIENT_REJECTED $label',
        );
        expect(
          session.state,
          isNot(PluginBleSessionState.initializing),
          reason: 'HOST_VERIFICATION_INSUFFICIENT_REJECTED $label',
        );
        await session.closed;
        expect(
          transport.operations.where((op) => op != 'discoverServices'),
          isEmpty,
          reason: 'HOST_VERIFICATION_INSUFFICIENT_REJECTED $label',
        );
      }
    },
  );

  test(
    'pre-handoff retirement requests teardown without waiting on plugin event',
    () async {
      final transport = SessionTransport()
        ..discoveryBlocker = Completer<void>();
      final terminal = Completer<void>();
      final session = PluginBleSession(
        transport: transport,
        authorized: () => true,
        runtimeAlive: () => true,
        cleanupTimeout: const Duration(milliseconds: 100),
        eventSink: (_) => terminal.future,
      );
      addTearDown(() {
        if (!terminal.isCompleted) terminal.complete();
        if (!transport.discoveryBlocker!.isCompleted) {
          transport.discoveryBlocker!.complete();
        }
      });
      final connecting = session.connect().then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      await Future<void>.delayed(Duration.zero);
      expect(transport.discoverServicesCalls, 1);

      final retirement = session.retire();
      await Future<void>.delayed(Duration.zero);

      expect(
        transport.disconnectConfirmedCalls,
        1,
        reason: 'PREHANDOFF_TERMINAL_EVENT_POSTPONES_TEARDOWN',
      );
      expect(
        terminal.isCompleted,
        isFalse,
        reason: 'PREHANDOFF_TERMINAL_EVENT_POSTPONES_TEARDOWN',
      );
      transport.discoveryBlocker!.complete();
      expect(await connecting, isA<PluginBleException>());
      await retirement;
      await session.closed;
    },
  );

  test('host verification timeout retires without granting authority', () {
    fakeAsync((async) {
      final transport = SessionTransport()
        ..discoveryBlocker = Completer<void>();
      final session = PluginBleSession(
        transport: transport,
        authorized: () => true,
        runtimeAlive: () => true,
      );
      Object? outcome;
      var settled = false;
      session.connect().then<void>(
        (_) {
          settled = true;
        },
        onError: (Object error) {
          settled = true;
          outcome = error;
        },
      );
      async.flushMicrotasks();
      expect(
        transport.discoverServicesCalls,
        1,
        reason: 'HOST_VERIFICATION_TIMEOUT',
      );
      expect(settled, isFalse, reason: 'HOST_VERIFICATION_TIMEOUT');
      expect(session.state, PluginBleSessionState.connecting);

      async.elapse(const Duration(minutes: 5));
      async.flushMicrotasks();

      expect(settled, isTrue, reason: 'HOST_VERIFICATION_TIMEOUT');
      expect(
        outcome,
        isA<TimeoutException>(),
        reason: 'HOST_VERIFICATION_TIMEOUT',
      );
      expect(
        session.state,
        PluginBleSessionState.closed,
        reason: 'HOST_VERIFICATION_TIMEOUT',
      );
      expect(transport.operations, [
        'discoverServices',
      ], reason: 'HOST_VERIFICATION_TIMEOUT');
      expect(transport.disposed, isTrue, reason: 'HOST_VERIFICATION_TIMEOUT');
    });
  });

  test(
    'revocation and link loss interrupt host verification promptly',
    () async {
      for (final linkLost in [false, true]) {
        final transport = SessionTransport()
          ..discoveryBlocker = Completer<void>();
        final session = PluginBleSession(
          transport: transport,
          authorized: () => true,
          runtimeAlive: () => true,
        );
        Object? outcome;
        var settled = false;
        session.connect().then<void>(
          (_) {
            settled = true;
          },
          onError: (Object error) {
            settled = true;
            outcome = error;
          },
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          transport.discoverServicesCalls,
          1,
          reason: 'HOST_VERIFICATION_INTERRUPTED linkLost=$linkLost',
        );
        expect(
          settled,
          isFalse,
          reason: 'HOST_VERIFICATION_INTERRUPTED linkLost=$linkLost',
        );
        if (linkLost) {
          transport.states.add(ConnectionState.disconnected);
        } else {
          session.revoke();
        }
        await session.closed;
        await Future<void>.delayed(Duration.zero);
        expect(
          settled,
          isTrue,
          reason: 'HOST_VERIFICATION_INTERRUPTED linkLost=$linkLost',
        );
        expect(
          outcome,
          isA<PluginBleException>(),
          reason: 'HOST_VERIFICATION_INTERRUPTED linkLost=$linkLost',
        );
        expect(transport.operations, [
          'discoverServices',
        ], reason: 'HOST_VERIFICATION_INTERRUPTED linkLost=$linkLost');
        transport.discoveryBlocker!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(
          session.state,
          PluginBleSessionState.closed,
          reason: 'HOST_VERIFICATION_INTERRUPTED linkLost=$linkLost',
        );
        expect(transport.operations, [
          'discoverServices',
        ], reason: 'HOST_VERIFICATION_INTERRUPTED linkLost=$linkLost');
      }
    },
  );

  test(
    'direct GATT operations never reach transport for protected service',
    () async {
      final transport = SessionTransport();
      final session = PluginBleSession(
        transport: transport,
        authorized: () => true,
        runtimeAlive: () => true,
      );
      await session.connect();
      final validSubscription = await session.call(session.id, 'subscribe', {
        'service': '0ffe',
        'characteristic': 'ff11',
      });
      final before = List<String>.of(transport.operations);
      for (final service in protectedServiceVariants) {
        await expectLater(
          session.call(session.id, 'read', {
            'service': service,
            'characteristic': 'ff11',
          }),
          throwsA(
            isA<PluginBleException>().having(
              (error) => error.code,
              'code',
              'permission_denied',
            ),
          ),
          reason: 'PLUGIN_A000_OPERATION_BOUNDARY read $service',
        );
        await expectLater(
          session.call(session.id, 'write', {
            'service': service,
            'characteristic': 'ff11',
            'data': 'AQ==',
          }),
          throwsA(
            isA<PluginBleException>().having(
              (error) => error.code,
              'code',
              'permission_denied',
            ),
          ),
          reason: 'PLUGIN_A000_OPERATION_BOUNDARY write $service',
        );
        await expectLater(
          session.call(session.id, 'subscribe', {
            'service': service,
            'characteristic': 'ff11',
          }),
          throwsA(
            isA<PluginBleException>().having(
              (error) => error.code,
              'code',
              'permission_denied',
            ),
          ),
          reason: 'PLUGIN_A000_OPERATION_BOUNDARY subscribe $service',
        );
      }
      expect(
        transport.operations,
        before,
        reason: 'PLUGIN_A000_OPERATION_BOUNDARY',
      );
      expect(session.subscriptionCount, 1);

      expect(
        await session.call(session.id, 'read', gattArgs),
        'AQ==',
        reason: 'VALID_PLUGIN_OPERATION_CONTROL',
      );
      await session.call(session.id, 'write', gattArgs);
      await session.call(session.id, 'unsubscribe', {
        'subscription': validSubscription,
      });
      expect(session.subscriptionCount, 0);
      expect(
        transport.operations.where((op) => op.startsWith('read:')).length,
        1,
        reason: 'VALID_PLUGIN_OPERATION_CONTROL',
      );
      expect(
        transport.writes,
        hasLength(1),
        reason: 'VALID_PLUGIN_OPERATION_CONTROL',
      );
      await session.retire();
      await session.closed;
    },
  );

  test('cleanup authority cannot target protected machine service', () async {
    final transport = SessionTransport();
    final session = PluginBleSession(
      transport: transport,
      authorized: () => true,
      runtimeAlive: () => true,
    );
    await session.connect();
    session.markReady();
    await session.retire(
      cleanup: (authority) async {
        for (final service in protectedServiceVariants) {
          await expectLater(
            session.call(authority, 'read', {
              'service': service,
              'characteristic': 'ff11',
            }),
            throwsA(
              isA<PluginBleException>().having(
                (error) => error.code,
                'code',
                'permission_denied',
              ),
            ),
            reason: 'PLUGIN_A000_CLEANUP_BOUNDARY read $service',
          );
          await expectLater(
            session.call(authority, 'write', {
              'service': service,
              'characteristic': 'ff11',
              'data': 'AQ==',
            }),
            throwsA(
              isA<PluginBleException>().having(
                (error) => error.code,
                'code',
                'permission_denied',
              ),
            ),
            reason: 'PLUGIN_A000_CLEANUP_BOUNDARY write $service',
          );
          await expectLater(
            session.call(authority, 'subscribe', {
              'service': service,
              'characteristic': 'ff11',
            }),
            throwsA(isA<PluginBleException>()),
            reason: 'PLUGIN_A000_CLEANUP_BOUNDARY subscribe $service',
          );
        }
        await session.call(authority, 'write', {
          'service': '0ffe',
          'characteristic': 'ff11',
          'data': 'AQ==',
        });
      },
    );
    await session.closed;
    expect(
      transport.operations.where((op) => op.contains('a000')),
      isEmpty,
      reason: 'PLUGIN_A000_CLEANUP_BOUNDARY',
    );
    expect(
      transport.writes,
      hasLength(1),
      reason: 'VALID_PLUGIN_OPERATION_CONTROL',
    );
  });

  test('caller rejection does not settle the native dispatch', () async {
    final transport = SessionTransport()..writeCompletion = Completer<void>();
    final session = PluginBleSession(
      transport: transport,
      authorized: () => true,
      runtimeAlive: () => true,
    );
    await session.connect();
    final call = session.callWithSettlement(session.id, 'write', gattArgs);

    var settled = false;
    call.settlement.then((_) => settled = true);
    final retirement = session.retire();
    await expectLater(
      call.result,
      throwsA(
        isA<PluginBleException>().having(
          (error) => error.code,
          'code',
          'stale_session',
        ),
      ),
    );
    expect(settled, isFalse);
    transport.writeCompletion!.complete();
    await call.settlement;
    expect(settled, isTrue);
    await retirement;
    await session.closed;
  });

  test('retirement gives only its invocation cleanup authority and retains native ownership', () async {
    final transport = SessionTransport()..nativeTeardown = Completer<void>();
    final session = PluginBleSession(
      transport: transport,
      authorized: () => true,
      runtimeAlive: () => true,
    );
    await session.connect();
    session.markReady();
    String? cleanupAuthority;
    await session.retire(
      cleanup: (authority) async {
        cleanupAuthority = authority;
        expect(session.state, PluginBleSessionState.retiring);
        await expectLater(
          session.call(session.id, 'write', gattArgs),
          throwsA(isA<PluginBleException>()),
        );
        await expectLater(
          session.call(authority, 'subscribe', gattArgs),
          throwsA(isA<PluginBleException>()),
        );
        await session.call(authority, 'write', gattArgs);
      },
    );
    expect(session.state, PluginBleSessionState.revoked);
    await expectLater(
      session.call(cleanupAuthority!, 'write', gattArgs),
      throwsA(isA<PluginBleException>()),
    );
    expect(transport.disposed, isFalse);
    transport.nativeTeardown!.complete();
    await session.closed;
    expect(transport.disposed, isTrue);
    expect(session.state, PluginBleSessionState.closed);
  });

  test('hanging cleanup is bounded without plugin cooperation', () {
    fakeAsync((async) {
      final session = PluginBleSession(
        transport: SessionTransport(),
        authorized: () => true,
        runtimeAlive: () => true,
        cleanupTimeout: const Duration(seconds: 1),
      );
      session.connect();
      async.flushMicrotasks();
      session.retire(cleanup: (_) => Completer<void>().future);
      async.flushMicrotasks();
      expect(session.state, PluginBleSessionState.retiring);
      async.elapse(const Duration(seconds: 1));
      async.flushMicrotasks();
      expect(session.state, PluginBleSessionState.closed);
    });
  });

  test('throwing cleanup, repeated disconnect and revoked runtime still clean native resources', () async {
    final transport = SessionTransport();
    var cleanupCalls = 0;
    final session = PluginBleSession(
      transport: transport,
      authorized: () => true,
      runtimeAlive: () => true,
    );
    await session.connect();
    await session.retire(
      cleanup: (_) async {
        cleanupCalls++;
        throw StateError('cleanup');
      },
    );
    await session.retire(
      cleanup: (_) async {
        cleanupCalls++;
      },
    );
    await session.closed;
    expect(cleanupCalls, 1);
    expect(transport.disposed, isTrue);
  });

  test(
    'permission loss causes no native operation and interrupts cleanup',
    () async {
      var permitted = true;
      final session = PluginBleSession(
        transport: SessionTransport(),
        authorized: () => permitted,
        runtimeAlive: () => true,
      );
      await session.connect();
      final retiring = session.retire(cleanup: (_) => Completer<void>().future);
      permitted = false;
      session.revoke();
      await retiring;
      await session.closed;
      await expectLater(
        session.call(session.id, 'write', gattArgs),
        throwsA(isA<PluginBleException>()),
      );
    },
  );

  test('setup notifications are retained and old unsubscribe cannot remove replacement', () async {
    final events = <Map<String, dynamic>>[];
    final session = PluginBleSession(
      transport: SessionTransport(),
      authorized: () => true,
      runtimeAlive: () => true,
      eventSink: (event) async {
        events.add(event);
      },
    );
    await session.connect();
    final first = await session.call(session.id, 'subscribe', gattArgs);
    final second = await session.call(session.id, 'subscribe', gattArgs);
    await session.call(session.id, 'unsubscribe', {'subscription': first});
    expect(session.subscriptionCount, 1);
    expect(first, isNot(second));
    expect(
      events.where((event) => event['type'] == 'notification'),
      isNotEmpty,
    );
    await session.retire();
    await session.closed;
  });

  test(
    'retirement settles pending callers once and fences late native completion',
    () async {
      final transport = SessionTransport()..writeCompletion = Completer<void>();
      final session = PluginBleSession(
        transport: transport,
        authorized: () => true,
        runtimeAlive: () => true,
      );
      await session.connect();
      final result = expectLater(
        session.call(session.id, 'write', gattArgs),
        throwsA(isA<PluginBleException>()),
      );
      await session.retire();
      await result;
      transport.writeCompletion!.complete();
      await session.closed;
      expect(session.state, PluginBleSessionState.closed);
    },
  );

  test(
    'payload and pending operation limits reject without native writes',
    () async {
      final transport = SessionTransport()..writeCompletion = Completer<void>();
      final session = PluginBleSession(
        transport: transport,
        authorized: () => true,
        runtimeAlive: () => true,
        maxPendingOperations: 1,
      );
      await session.connect();
      await expectLater(
        session.call(session.id, 'write', {...gattArgs, 'data': 'A' * 22000}),
        throwsA(isA<PluginBleException>()),
      );
      expect(transport.writes, isEmpty);
      final write = expectLater(
        session.call(session.id, 'write', gattArgs),
        throwsA(isA<PluginBleException>()),
      );
      await expectLater(
        session.call(session.id, 'read', gattArgs),
        throwsA(isA<PluginBleException>()),
      );
      await session.retire();
      transport.writeCompletion!.complete();
      await write;
      await session.closed;
    },
  );
}
