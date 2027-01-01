import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/foreground_service.dart';

void main() {
  group('ForegroundServiceGraceTimer', () {
    late ForegroundServiceGraceTimer timer;
    bool stopCalled = false;
    bool startCalled = false;

    setUp(() {
      stopCalled = false;
      startCalled = false;
      timer = ForegroundServiceGraceTimer(
        gracePeriod: Duration(minutes: 5),
        onStop: () async {
          stopCalled = true;
          return true;
        },
        onStart: () async {
          startCalled = true;
          return true;
        },
      );
    });

    tearDown(() {
      timer.dispose();
    });

    test('does not stop immediately on disconnect', () {
      fakeAsync((async) {
        timer.onMachineDisconnected();
        expect(stopCalled, isFalse);
      });
    });

    test('stops after grace period expires', () {
      fakeAsync((async) {
        timer.onMachineDisconnected();
        async.elapse(Duration(minutes: 5, seconds: 1));
        expect(stopCalled, isTrue);
      });
    });

    test('does not stop before grace period expires', () {
      fakeAsync((async) {
        timer.onMachineDisconnected();
        async.elapse(Duration(minutes: 4));
        expect(stopCalled, isFalse);
      });
    });

    test('cancels stop if machine reconnects during grace period', () {
      fakeAsync((async) {
        timer.onMachineDisconnected();
        async.elapse(Duration(minutes: 2));
        timer.onMachineConnected();
        async.elapse(Duration(minutes: 5));
        expect(stopCalled, isFalse);
      });
    });

    test('does not call onStart on connect if service was never stopped', () {
      fakeAsync((async) {
        timer.onMachineDisconnected();
        async.elapse(Duration(minutes: 2));
        timer.onMachineConnected();
        expect(startCalled, isFalse);
      });
    });

    test('restarts service on connect if previously stopped', () {
      fakeAsync((async) {
        timer.onMachineDisconnected();
        async.elapse(Duration(minutes: 6));
        expect(stopCalled, isTrue);

        startCalled = false;
        timer.onMachineConnected();
        async.flushMicrotasks();
        expect(startCalled, isTrue);
      });
    });
  });

  group('ForegroundServiceGraceTimer keepRunning', () {
    late ForegroundServiceGraceTimer timer;
    late int stopCalls;
    late int startCalls;

    ForegroundServiceGraceTimer build({
      bool keepRunning = false,
      Future<bool> Function()? onStop,
      Future<bool> Function()? onStart,
    }) => ForegroundServiceGraceTimer(
      keepRunning: keepRunning,
      onStop:
          onStop ??
          () async {
            stopCalls++;
            return true;
          },
      onStart:
          onStart ??
          () async {
            startCalls++;
            return true;
          },
    );

    setUp(() {
      stopCalls = 0;
      startCalls = 0;
    });

    tearDown(() => timer.dispose());

    test('enabled never stops the service on disconnect', () {
      fakeAsync((async) {
        timer = build(keepRunning: true);
        timer.onMachineDisconnected();
        async.elapse(const Duration(hours: 2));
        expect(stopCalls, 0);
      });
    });

    test('enabling during the grace period cancels the pending stop', () {
      fakeAsync((async) {
        timer = build();
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 2));
        timer.setKeepRunning(true);
        async.elapse(const Duration(hours: 1));
        expect(stopCalls, 0);
        expect(startCalls, 0);
      });
    });

    test('enabling after the grace stop restarts the service', () {
      fakeAsync((async) {
        timer = build();
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 6));
        expect(stopCalls, 1);
        timer.setKeepRunning(true);
        async.flushMicrotasks();
        expect(startCalls, 1);
        timer.onMachineConnected();
        async.flushMicrotasks();
        expect(startCalls, 1);
      });
    });

    test('disabling while disconnected arms the grace period immediately', () {
      fakeAsync((async) {
        timer = build(keepRunning: true);
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 30));
        timer.setKeepRunning(false);
        async.elapse(const Duration(minutes: 4));
        expect(stopCalls, 0);
        async.elapse(const Duration(minutes: 2));
        expect(stopCalls, 1);
      });
    });

    test('disabling while connected does not stop the service', () {
      fakeAsync((async) {
        timer = build(keepRunning: true);
        timer.onMachineConnected();
        timer.setKeepRunning(false);
        async.elapse(const Duration(hours: 1));
        expect(stopCalls, 0);
      });
    });

    test('disabled keeps the existing grace behaviour', () {
      fakeAsync((async) {
        timer = build(keepRunning: true);
        timer.setKeepRunning(false);
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 6));
        expect(stopCalls, 1);
      });
    });

    test('failed restart keeps the service stopped and retries on connect', () {
      fakeAsync((async) {
        var startAttempts = 0;
        var allowStart = false;
        timer = build(
          onStart: () async {
            startAttempts++;
            return allowStart;
          },
        );
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 6));
        expect(timer.serviceStoppedForTesting, isTrue);

        timer.setKeepRunning(true);
        async.flushMicrotasks();
        expect(startAttempts, 1);
        expect(timer.serviceStoppedForTesting, isTrue);

        allowStart = true;
        timer.onMachineConnected();
        async.flushMicrotasks();
        expect(startAttempts, 2);
        expect(timer.serviceStoppedForTesting, isFalse);
      });
    });

    test('throwing restart keeps the service stopped', () {
      fakeAsync((async) {
        var startAttempts = 0;
        timer = build(
          onStart: () async {
            startAttempts++;
            throw StateError('start failed');
          },
        );
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 6));
        timer.setKeepRunning(true);
        async.flushMicrotasks();
        expect(startAttempts, 1);
        expect(timer.serviceStoppedForTesting, isTrue);
      });
    });

    test(
      'connect during a failing in-flight start retries and ends running',
      () {
        fakeAsync((async) {
          final firstStart = Completer<bool>();
          var startAttempts = 0;
          timer = build(
            onStart: () async {
              startAttempts++;
              if (startAttempts == 1) return firstStart.future;
              return true;
            },
          );
          timer.onMachineDisconnected();
          async.elapse(const Duration(minutes: 6));
          expect(timer.serviceStoppedForTesting, isTrue);

          timer.setKeepRunning(true);
          async.flushMicrotasks();
          expect(startAttempts, 1);

          timer.onMachineConnected();
          async.flushMicrotasks();
          expect(startAttempts, 1);

          firstStart.complete(false);
          async.flushMicrotasks();
          expect(startAttempts, 2);
          expect(timer.serviceStoppedForTesting, isFalse);
        });
      },
    );

    test('start waits for an in-flight stop before restarting', () {
      fakeAsync((async) {
        final stop = Completer<bool>();
        final events = <String>[];
        timer = build(
          onStop: () async {
            events.add('stop-start');
            final result = await stop.future;
            events.add('stop-end:$result');
            return result;
          },
          onStart: () async {
            events.add('start');
            return true;
          },
        );
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 6));
        expect(events, ['stop-start']);

        timer.setKeepRunning(true);
        async.flushMicrotasks();
        expect(events, ['stop-start']);

        stop.complete(true);
        async.flushMicrotasks();
        expect(events, ['stop-start', 'stop-end:true', 'start']);
        expect(timer.serviceStoppedForTesting, isFalse);
      });
    });

    test('failed stop leaves the service running', () {
      fakeAsync((async) {
        timer = build(onStop: () async => false);
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 6));
        expect(stopCalls, 0);
        expect(timer.serviceStoppedForTesting, isFalse);

        timer.setKeepRunning(true);
        async.flushMicrotasks();
        expect(startCalls, 0);
      });
    });

    test('throwing stop leaves the service running', () {
      fakeAsync((async) {
        timer = build(onStop: () async => throw StateError('stop failed'));
        timer.onMachineDisconnected();
        async.elapse(const Duration(minutes: 6));
        expect(timer.serviceStoppedForTesting, isFalse);
      });
    });

    test('cold-start disconnected disable arms the grace timer', () {
      fakeAsync((async) {
        timer = build(keepRunning: true);
        timer.onMachineDisconnectedObserved();
        timer.setKeepRunning(false);
        expect(timer.hasGraceTimerForTesting, isTrue);
        async.elapse(const Duration(minutes: 4));
        expect(stopCalls, 0);
        async.elapse(const Duration(minutes: 2));
        expect(stopCalls, 1);
      });
    });
  });

  group('ForegroundTaskService watchMachineConnection', () {
    setUp(() => ForegroundTaskService.setKeepRunning(false));
    tearDown(() => ForegroundTaskService.setKeepRunning(false));

    test('propagates keepRunning and tracks cold-start disconnect', () async {
      final stream = StreamController<dynamic>(sync: true);
      final token = ForegroundTaskService.watchMachineConnection(stream.stream);
      final timer = ForegroundTaskService.graceTimerForTesting!;
      addTearDown(() async {
        ForegroundTaskService.unwatchMachineConnection(token);
        await stream.close();
      });

      expect(timer.keepRunningForTesting, isFalse);
      ForegroundTaskService.setKeepRunning(true);
      expect(timer.keepRunningForTesting, isTrue);

      stream.add(null);
      expect(timer.machineDisconnectedForTesting, isTrue);

      ForegroundTaskService.setKeepRunning(false);
      expect(timer.keepRunningForTesting, isFalse);
      expect(timer.hasGraceTimerForTesting, isTrue);
    });

    test('passes keepRunning into a newly watched timer', () async {
      ForegroundTaskService.setKeepRunning(true);
      final stream = StreamController<dynamic>(sync: true);
      final token = ForegroundTaskService.watchMachineConnection(stream.stream);
      final timer = ForegroundTaskService.graceTimerForTesting!;
      addTearDown(() async {
        ForegroundTaskService.unwatchMachineConnection(token);
        await stream.close();
      });

      expect(timer.keepRunningForTesting, isTrue);
    });
  });
}
