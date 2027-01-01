import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:reaprime/src/models/device/device.dart' show ConnectionState;
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/services/serial/serial_service_android.dart';
import 'package:reaprime/src/services/serial/serial_service_desktop.dart';
import 'package:reaprime/src/services/serial/serial_writer.dart';
// ignore: depend_on_referenced_packages
import 'package:usb_serial/usb_serial.dart';

class _FakeConfig extends Fake implements SerialPortConfig {
  @override
  int address = 0;
  @override
  int baudRate = 0;
  @override
  int bits = 0;
  @override
  int parity = 0;
  @override
  int stopBits = 0;
  @override
  int rts = 0;
  @override
  int cts = 0;
  @override
  int dtr = 0;
  @override
  int dsr = 0;
  @override
  int xonXoff = 0;

  @override
  void setFlowControl(int value) {}

  @override
  void dispose() {}
}

class _FakeDesktopPort extends Fake implements SerialPort {
  final _config = _FakeConfig();
  bool _isOpen = false;

  @override
  String get name => 'test-serial';
  @override
  String? get description => 'test serial';
  @override
  String? get manufacturer => 'test';
  @override
  bool get isOpen => _isOpen;
  @override
  int get address => 7;
  @override
  SerialPortConfig get config => _config;

  @override
  Future<bool> open({required int mode}) async {
    _isOpen = true;
    return true;
  }

  @override
  Future<void> setConfig(SerialPortConfig config) async {}

  @override
  void dispose() {
    _isOpen = false;
  }

  void markClosed() {
    _isOpen = false;
  }
}

class _ScriptedSerialPort extends Fake implements SerialPort {
  _ScriptedSerialPort(this.result, {this.error});

  final int? result;
  final Object? error;

  @override
  Future<int> write(Uint8List bytes, {int timeout = -1}) async {
    final failure = error;
    if (failure != null) throw failure;
    return result!;
  }

  @override
  int get bytesToWrite => 0;
}

class _FakeReader implements SerialPortReader {
  _FakeReader(this._port);

  final SerialPort _port;
  final _stream = StreamController<Uint8List>.broadcast();

  @override
  SerialPort get port => _port;
  @override
  Stream<Uint8List> get stream => _stream.stream;
  @override
  Future<void> close() async {}
}

class _FakeUsbPort extends Fake implements UsbPort {
  final List<List<int>> writes = [];
  final _input = StreamController<Uint8List>.broadcast();
  bool opened = false;

  @override
  Future<bool> open() async {
    opened = true;
    return true;
  }

  @override
  Future<bool> close() async {
    opened = false;
    return true;
  }

  @override
  Future<void> setDTR(bool value) async {}
  @override
  Future<void> setRTS(bool value) async {}
  @override
  Future<void> setPortParameters(
    int baudRate,
    int dataBits,
    int stopBits,
    int parity,
  ) async {}
  @override
  Stream<Uint8List>? get inputStream => _input.stream;
  Completer<void>? nextWriteGate;

  @override
  Future<void> write(Uint8List data) async {
    writes.add(data.toList());
    final gate = nextWriteGate;
    if (gate != null) {
      nextWriteGate = null;
      await gate.future;
    }
  }
}

class _FakeStallSerialWriter extends SerialWriter {
  _FakeStallSerialWriter(this._error, {this.onWrite})
    : super.withCommandHandler((_) async {});

  final Object? Function() _error;
  final void Function(Uint8List)? onWrite;

  @override
  Future<void> write(Uint8List bytes) {
    onWrite?.call(bytes);
    final error = _error();
    if (error != null) return Future.error(error);
    return super.write(bytes);
  }

  @override
  Future<void> writeGuarded(
    Uint8List bytes, {
    required void Function() beforeDispatch,
  }) {
    onWrite?.call(bytes);
    final error = _error();
    if (error != null) {
      beforeDispatch();
      return Future.error(error);
    }
    return super.writeGuarded(bytes, beforeDispatch: beforeDispatch);
  }
}

class _DelayedCloseSerialWriter extends SerialWriter {
  _DelayedCloseSerialWriter(super.handler, this.closeGate)
    : super.withCommandHandler();

  final Completer<void> closeGate;

  @override
  Future<void> close() async {
    await closeGate.future;
    await super.close();
  }
}

UsbDevice _usbDevice() => UsbDevice(
  '/dev/bus/usb/001/002',
  0x2e8a,
  0x000a,
  'Bengle',
  'Decent Espresso',
  1002,
  'TEST-SERIAL',
  4,
);

void main() {
  group('SerialWriter guarded handoff', () {
    test('occupied ordinary write defers guarded start; rejected start leaves cleanup and control', () async {
      final writes = <List<int>>[];
      final activeEntered = Completer<void>();
      final releaseActive = Completer<void>();
      final writer = SerialWriter.withCommandHandler((bytes) async {
        writes.add(bytes.toList());
        if (!activeEntered.isCompleted) {
          activeEntered.complete();
          await releaseActive.future;
        }
      });
      addTearDown(() async {
        if (!releaseActive.isCompleted) releaseActive.complete();
        await writer.close();
      });

      final ordinary = writer.write(Uint8List.fromList([0x02]));
      await activeEntered.future;

      var startGuardCalls = 0;
      var cancelled = false;
      final start = writer
          .writeGuarded(
            Uint8List.fromList([0x17]),
            beforeDispatch: () {
              startGuardCalls++;
              if (cancelled) throw StateError('start cancelled');
            },
          )
          .then<Object?>((_) => null, onError: (Object error) => error);
      await pumpEventQueue();
      expect(
        startGuardCalls,
        0,
        reason:
            'SERIAL_GUARD_DEFERRED_UNTIL_OLDER_WRITES_DRAIN: guarded start '
            'must wait for the active ordinary write before evaluating',
      );

      final cleanup = writer.write(Uint8List.fromList([0x03]));
      cancelled = true;
      releaseActive.complete();
      await ordinary;
      await cleanup;

      expect(
        await start,
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'start cancelled',
        ),
        reason:
            'SERIAL_GUARDED_REJECTION_AT_HANDOFF: rejected guarded start '
            'must reject only that write',
      );
      expect(
        writes,
        [
          [0x02],
          [0x03],
        ],
        reason:
            'SERIAL_GUARDED_REJECTION_AT_HANDOFF_ZERO_NATIVE_WRITE: cleanup '
            'write is unaffected and no start reaches native write',
      );
      expect(startGuardCalls, 1);

      var controlGuardCalls = 0;
      await writer.writeGuarded(
        Uint8List.fromList([0x18]),
        beforeDispatch: () => controlGuardCalls++,
      );
      expect(controlGuardCalls, 1);
      expect(
        writes,
        [
          [0x02],
          [0x03],
          [0x18],
        ],
        reason:
            'SERIAL_ADJACENT_CONTROL_SINGLE_NATIVE_WRITE: uncancelled guarded '
            'control writes exactly once',
      );
    });

    test(
      'guarded handoff preempts later ordinary submissions after active write',
      () async {
        final writes = <List<int>>[];
        final activeEntered = Completer<void>();
        final releaseActive = Completer<void>();
        final writer = SerialWriter.withCommandHandler((bytes) async {
          writes.add(bytes.toList());
          if (!activeEntered.isCompleted) {
            activeEntered.complete();
            await releaseActive.future;
          }
        });
        addTearDown(() async {
          if (!releaseActive.isCompleted) releaseActive.complete();
          await writer.close();
        });

        final active = writer.write(Uint8List.fromList([0x01]));
        await activeEntered.future;

        var guardCalls = 0;
        final guarded = writer.writeGuarded(
          Uint8List.fromList([0x10]),
          beforeDispatch: () {
            guardCalls++;
            expect(writes, [
              [0x01],
            ], reason: 'SERIAL_GUARDED_HANDOFF_WAITS_FOR_ACTIVE_ONLY');
          },
        );
        await pumpEventQueue();

        final laterOrdinary = [
          for (var i = 0; i < 5; i++)
            writer.write(Uint8List.fromList([0x20 + i])),
        ];
        await pumpEventQueue();
        expect(
          writes,
          [
            [0x01],
          ],
          reason: 'SERIAL_LATER_ORDINARY_DOES_NOT_OVERTAKE_GUARDED_HANDOFF_BEFORE_ACTIVE_DRAINS',
        );

        releaseActive.complete();
        await active;
        await guarded;
        await Future.wait(laterOrdinary);

        expect(guardCalls, 1);
        expect(writes, [
          [0x01],
          [0x10],
          [0x20],
          [0x21],
          [0x22],
          [0x23],
          [0x24],
        ], reason: 'SERIAL_GUARDED_PRIORITY_HANDOFF_ORDER');
      },
    );

    test('ordinary write submitted while guarded dispatch runs stays behind deferred ordinary queue', () async {
      final writes = <List<int>>[];
      final activeEntered = Completer<void>();
      final releaseActive = Completer<void>();
      final guardedEntered = Completer<void>();
      final releaseGuarded = Completer<void>();
      final writer = SerialWriter.withCommandHandler((bytes) async {
        writes.add(bytes.toList());
        if (bytes.length == 1 && bytes[0] == 0x01) {
          if (!activeEntered.isCompleted) activeEntered.complete();
          await releaseActive.future;
        } else if (bytes.length == 1 && bytes[0] == 0x10) {
          if (!guardedEntered.isCompleted) guardedEntered.complete();
          await releaseGuarded.future;
        }
      });
      addTearDown(() async {
        if (!releaseActive.isCompleted) releaseActive.complete();
        if (!releaseGuarded.isCompleted) releaseGuarded.complete();
        await writer.close();
      });

      final active = writer.write(Uint8List.fromList([0x01]));
      await activeEntered.future;
      final guarded = writer.writeGuarded(
        Uint8List.fromList([0x10]),
        beforeDispatch: () {},
      );
      await pumpEventQueue();
      final deferred = writer.write(Uint8List.fromList([0x02]));
      await pumpEventQueue();

      releaseActive.complete();
      await active;
      await guardedEntered.future;
      final later = writer.write(Uint8List.fromList([0x03]));
      await pumpEventQueue();
      expect(writes, [
        [0x01],
        [0x10],
      ], reason: 'SERIAL_LATER_ORDINARY_WAITS_BEHIND_DEFERRED_QUEUE');

      releaseGuarded.complete();
      await guarded;
      await Future.wait([deferred, later]);
      expect(writes, [
        [0x01],
        [0x10],
        [0x02],
        [0x03],
      ], reason: 'SERIAL_DEFERRED_ORDINARY_FIFO_PRESERVED_DURING_GUARD');
    });

    test(
      'guarded queue-full is typed while raw write bounds stay unchanged',
      () async {
        final writes = <List<int>>[];
        final activeEntered = Completer<void>();
        final releaseActive = Completer<void>();
        final writer = SerialWriter.withCommandHandler((bytes) async {
          writes.add(bytes.toList());
          if (!activeEntered.isCompleted) {
            activeEntered.complete();
            await releaseActive.future;
          }
        });
        addTearDown(() async {
          if (!releaseActive.isCompleted) releaseActive.complete();
          await writer.close();
        });

        final active = writer.write(Uint8List.fromList([0x01]));
        await activeEntered.future;
        var cancelled = false;
        final guarded = writer
            .writeGuarded(
              Uint8List.fromList([0xf0]),
              beforeDispatch: () {
                if (cancelled) throw StateError('cancelled guarded start');
              },
            )
            .then<Object?>((_) => null, onError: (Object error) => error);
        final secondGuarded = writer
            .writeGuarded(Uint8List.fromList([0xf1]), beforeDispatch: () {})
            .then<Object?>((_) => null, onError: (Object error) => error);
        await expectLater(
          writer.writeGuarded(
            Uint8List.fromList([0xfe]),
            beforeDispatch: () {},
          ),
          throwsA(isA<SerialGuardedWriteQueueFullException>()),
          reason: 'SERIAL_GUARDED_QUEUE_FULL_TYPED',
        );
        final raw = <Future<void>>[];
        for (var i = 0; i < 31; i++) {
          raw.add(writer.write(Uint8List.fromList([i])));
        }
        await expectLater(
          writer.write(Uint8List.fromList([0xff])),
          throwsStateError,
          reason: 'SERIAL_RAW_QUEUE_FULL_CONTRACT_UNCHANGED',
        );
        cancelled = true;

        releaseActive.complete();
        await active;
        await Future.wait(raw);
        expect(
          await guarded,
          isA<StateError>(),
          reason: 'SERIAL_GUARDED_CANCEL_AT_HANDOFF_REJECTED',
        );
        expect(
          await secondGuarded,
          isNull,
          reason: 'SERIAL_GUARDED_QUEUE_WAIT_SURVIVES_WITH_ROOM',
        );
        expect(
          writes.where((bytes) => bytes.single == 0xf0),
          isEmpty,
          reason: 'SERIAL_CANCELLED_GUARD_ZERO_NATIVE_WRITE',
        );
        expect(
          writes.where((bytes) => bytes.single == 0xf1),
          hasLength(1),
          reason: 'SERIAL_GUARDED_QUEUE_WAIT_SURVIVES_WITH_ROOM',
        );
        expect(
          writes.where((bytes) => bytes.single == 0x00),
          isNotEmpty,
          reason: 'SERIAL_ORDINARY_LAST_SLOT_SURVIVES_GUARDED_CANCEL',
        );
      },
    );

    test(
      'cancelled unsent guard does not consume ordinary byte capacity',
      () async {
        final writes = <List<int>>[];
        final activeEntered = Completer<void>();
        final releaseActive = Completer<void>();
        final writer = SerialWriter.withCommandHandler((bytes) async {
          writes.add(bytes.toList());
          if (!activeEntered.isCompleted) {
            activeEntered.complete();
            await releaseActive.future;
          }
        });
        addTearDown(() async {
          if (!releaseActive.isCompleted) releaseActive.complete();
          await writer.close();
        });

        final active = writer.write(Uint8List(1000));
        await activeEntered.future;
        final guarded = writer
            .writeGuarded(
              Uint8List(400),
              beforeDispatch: () => throw StateError('cancelled guard'),
            )
            .then<Object?>((_) => null, onError: (Object error) => error);
        final idle = writer.write(Uint8List(64536));
        await expectLater(
          writer.write(Uint8List(1)),
          throwsStateError,
          reason: 'SERIAL_RAW_BYTE_BOUND_CONTRACT_UNCHANGED',
        );

        releaseActive.complete();
        await active;
        await idle;
        expect(
          await guarded,
          isA<StateError>(),
          reason: 'SERIAL_CANCELLED_GUARD_REJECTED_AT_HANDOFF',
        );
        expect(writes.map((bytes) => bytes.length), [1000, 64536]);
        expect(
          writes.any((bytes) => bytes.length == 400),
          isFalse,
          reason: 'SERIAL_CANCELLED_GUARD_ZERO_NATIVE_BYTES',
        );
      },
    );

    test('close cancels unsent guarded start and retires the writer', () async {
      final writes = <List<int>>[];
      final activeEntered = Completer<void>();
      final releaseActive = Completer<void>();
      final writer = SerialWriter.withCommandHandler((bytes) async {
        writes.add(bytes.toList());
        if (!activeEntered.isCompleted) {
          activeEntered.complete();
          await releaseActive.future;
        }
      });
      addTearDown(() async {
        if (!releaseActive.isCompleted) releaseActive.complete();
        await writer.close();
      });

      final active = writer.write(Uint8List.fromList([0x02]));
      await activeEntered.future;
      var guardCalls = 0;
      final start = writer
          .writeGuarded(
            Uint8List.fromList([0x17]),
            beforeDispatch: () => guardCalls++,
          )
          .then<Object?>((_) => null, onError: (Object error) => error);
      await pumpEventQueue();

      final closing = writer.close();
      expect(
        await start.timeout(
          const Duration(seconds: 1),
          onTimeout: () => 'close-timeout',
        ),
        isA<SerialGuardedWriteCancelledException>(),
        reason:
            'SERIAL_CLOSE_CANCELS_UNSENT_GUARDED: close rejects the unsent '
            'guarded write',
      );
      expect(guardCalls, 0, reason: 'SERIAL_CLOSE_SKIPS_UNSENT_GUARD');

      releaseActive.complete();
      await active;
      await closing;
      expect(writes, [
        [0x02],
      ], reason: 'SERIAL_CLOSE_NO_COMMAND_AFTER_RETIREMENT');
      await expectLater(
        writer.write(Uint8List.fromList([0x03])),
        throwsStateError,
        reason: 'SERIAL_RAW_CLOSE_CONTRACT_UNCHANGED',
      );
      await expectLater(
        writer.writeGuarded(Uint8List.fromList([0x04]), beforeDispatch: () {}),
        throwsA(isA<SerialGuardedWriteCancelledException>()),
        reason: 'SERIAL_GUARDED_WRITE_AFTER_CLOSE_CANCELS',
      );
    });
  });

  group('panel remediation 2 serial writer stall contract', () {
    test('SERIAL_WRITER_ZERO_PROGRESS_STALL_TYPED_TIMEOUT', () async {
      final port = _ScriptedSerialPort(0);
      Object? error;
      try {
        await SerialWriter.writeToPort(port, Uint8List.fromList([0x17]));
      } catch (e) {
        error = e;
      }
      expect(
        error,
        isA<SerialWriteStalledException>(),
        reason: 'SERIAL_WRITER_ZERO_PROGRESS_TYPED',
      );
      expect(
        error,
        isA<StateError>(),
        reason: 'SERIAL_WRITER_ORDINARY_CONTRACT',
      );
      expect(error.toString(), contains('stalled'));
    });

    test('SERIAL_WRITER_NEGATIVE_AND_NATIVE_ERRORS_ORDINARY_FAILURE', () async {
      Object? nativeError;
      try {
        await SerialWriter.writeToPort(
          _ScriptedSerialPort(
            null,
            error: const SerialPortError('native write failed', 5),
          ),
          Uint8List.fromList([0x17]),
        );
      } catch (e) {
        nativeError = e;
      }
      expect(nativeError, isA<SerialPortError>());
      expect(
        nativeError,
        isNot(isA<SerialWriteStalledException>()),
        reason: 'SERIAL_WRITER_NATIVE_ERROR_ORDINARY',
      );
    });
  });

  group('AndroidSerialPort guarded lifetime', () {
    test('guarded control is adjacent to port write and lifetime change cancels it', () async {
      final fakePort = _FakeUsbPort();
      final transport = AndroidSerialPort(device: _usbDevice(), port: fakePort);
      addTearDown(transport.dispose);
      await transport.connect();

      var guardCalls = 0;
      await transport.writeCommandGuarded(
        '<A>17',
        beforeDispatch: () {
          expect(
            fakePort.writes,
            isEmpty,
            reason: 'ANDROID_GUARD_RUNS_BEFORE_PORT_WRITE',
          );
          guardCalls++;
        },
      );
      expect(fakePort.writes, [
        utf8.encode('<A>17\n'),
      ], reason: 'ANDROID_GUARDED_CONTROL_SINGLE_PORT_WRITE');
      expect(guardCalls, 1);

      await expectLater(
        transport.writeCommandGuarded(
          '<A>16',
          beforeDispatch: () => throw StateError('android rejected'),
        ),
        throwsA(isA<StateError>()),
        reason: 'ANDROID_GUARD_THROW_ZERO_PORT_WRITE',
      );
      expect(fakePort.writes, hasLength(1));

      late Future<void> disconnected;
      final lifetimeOutcome = transport
          .writeCommandGuarded(
            '<A>16',
            beforeDispatch: () {
              disconnected = transport.disconnect();
            },
          )
          .then<Object?>((_) => null, onError: (Object error) => error);
      await disconnected;
      expect(
        await lifetimeOutcome,
        isA<SerialGuardedWriteCancelledException>(),
        reason: 'ANDROID_LIFETIME_CHANGE_ZERO_PORT_WRITE',
      );
      expect(
        fakePort.writes,
        hasLength(1),
        reason: 'ANDROID_LIFETIME_CHANGE_ZERO_PORT_WRITE',
      );

      await expectLater(
        transport.writeCommandGuarded('<A>16', beforeDispatch: () {}),
        throwsA(isA<SerialGuardedWriteCancelledException>()),
        reason: 'ANDROID_DISCONNECTED_LIFETIME_REJECTED',
      );
      expect(fakePort.writes, hasLength(1));

      await transport.connect();
      await transport.writeCommandGuarded('<A>18', beforeDispatch: () {});
      expect(
        fakePort.writes.last,
        utf8.encode('<A>18\n'),
        reason: 'ANDROID_RECONNECT_CONTROL_SINGLE_PORT_WRITE',
      );
      expect(fakePort.writes, hasLength(2));
    });

    test(
      'guarded ACK rechecks Android lifetime and rejects stale success',
      () async {
        final fakePort = _FakeUsbPort();
        final transport = AndroidSerialPort(
          device: _usbDevice(),
          port: fakePort,
        );
        addTearDown(transport.dispose);
        await transport.connect();
        final gate = Completer<void>();
        fakePort.nextWriteGate = gate;
        var guardCalls = 0;
        final outcome = transport
            .writeCommandGuarded('<A>17', beforeDispatch: () => guardCalls++)
            .then<Object?>((_) => null, onError: (Object error) => error);
        await pumpEventQueue();
        expect(fakePort.writes, [
          utf8.encode('<A>17\n'),
        ], reason: 'ANDROID_ACK_WRITE_SUBMITTED_BEFORE_HOLD');
        expect(guardCalls, 1);

        await transport.disconnect();
        gate.complete();
        expect(
          await outcome,
          isA<SerialGuardedWriteCancelledException>(),
          reason: 'ANDROID_ACK_LIFETIME_CHANGE_REJECTS_SUCCESS',
        );
        expect(fakePort.writes, hasLength(1));

        await transport.connect();
        await transport.writeCommandGuarded('<A>18', beforeDispatch: () {});
        expect(
          fakePort.writes.last,
          utf8.encode('<A>18\n'),
          reason: 'ANDROID_ACK_ADJACENT_CONTROL_SINGLE_PORT_WRITE',
        );
      },
    );

    test('dispose rejects guarded writes without port submission', () async {
      final fakePort = _FakeUsbPort();
      final transport = AndroidSerialPort(device: _usbDevice(), port: fakePort);
      await transport.connect();
      await transport.dispose();

      await expectLater(
        transport.writeCommandGuarded('<A>17', beforeDispatch: () {}),
        throwsA(isA<SerialGuardedWriteCancelledException>()),
        reason: 'ANDROID_DISPOSED_LIFETIME_REJECTED',
      );
      expect(fakePort.writes, isEmpty);
    });
  });

  group('desktop serial guarded lifetime', () {
    test(
      'guard rejection rejects only that write and leaves desktop connected',
      () async {
        final fakePort = _FakeDesktopPort();
        final reader = _FakeReader(fakePort);
        final writes = <String>[];
        final activeEntered = Completer<void>();
        final releaseActive = Completer<void>();
        var closeCalls = 0;
        final transport = createDesktopSerialPortForTest(
          fakePort,
          closePort: (address) async {
            closeCalls++;
            fakePort.markClosed();
            return true;
          },
          writerFactory: (_) => SerialWriter.withCommandHandler((bytes) async {
            writes.add(utf8.decode(bytes));
            if (!activeEntered.isCompleted) {
              activeEntered.complete();
              await releaseActive.future;
            }
          }),
          readerFactory: (_) => reader,
          configFactory: _FakeConfig.new,
        );
        addTearDown(() async {
          if (!releaseActive.isCompleted) releaseActive.complete();
          await transport.dispose();
        });
        await transport.connect();
        final guardedTransport = transport as GuardedSerialTransport;

        final ordinary = transport.writeCommand('<N>');
        await activeEntered.future;
        var guardCalls = 0;
        var cancelled = false;
        final guarded = guardedTransport
            .writeCommandGuarded(
              '<A>17',
              beforeDispatch: () {
                guardCalls++;
                if (cancelled) throw StateError('desktop cancelled');
              },
            )
            .then<Object?>((_) => null, onError: (Object error) => error);
        await pumpEventQueue();
        expect(
          guardCalls,
          0,
          reason:
              'DESKTOP_GUARD_DEFERRED_WHILE_ACTIVE_WRITE: guarded start waits '
              'for the active ordinary write',
        );

        final cleanup = transport.writeCommand('<A>02');
        cancelled = true;
        releaseActive.complete();
        await ordinary;
        await cleanup;

        expect(
          await guarded,
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'desktop cancelled',
          ),
          reason: 'DESKTOP_GUARD_THROW_REJECTS_ONLY_WRITE',
        );
        expect(writes, [
          '<N>\n',
          '<A>02\n',
        ], reason: 'DESKTOP_GUARD_THROW_ZERO_START_AND_KEEPS_CLEANUP');
        expect(
          await transport.connectionState.first,
          ConnectionState.connected,
          reason: 'DESKTOP_GUARD_THROW_NO_DISCONNECT',
        );
        expect(closeCalls, 0, reason: 'DESKTOP_GUARD_THROW_NO_DISCONNECT');

        var controlGuardCalls = 0;
        await guardedTransport.writeCommandGuarded(
          '<A>18',
          beforeDispatch: () => controlGuardCalls++,
        );
        expect(controlGuardCalls, 1);
        expect(writes, [
          '<N>\n',
          '<A>02\n',
          '<A>18\n',
        ], reason: 'DESKTOP_ADJACENT_CONTROL_SINGLE_WRITE');
      },
    );

    test(
      'desktop lifetime wait at mail handoff rejects stale guarded start',
      () async {
        final fakePort = _FakeDesktopPort();
        final reader = _FakeReader(fakePort);
        final writes = <String>[];
        final activeEntered = Completer<void>();
        final releaseActive = Completer<void>();
        final closeGate = Completer<void>();
        var writerCount = 0;
        var closeCalls = 0;
        Future<void> handle(Uint8List bytes) async {
          writes.add(utf8.decode(bytes));
          if (!activeEntered.isCompleted) {
            activeEntered.complete();
            await releaseActive.future;
          }
        }

        final transport = createDesktopSerialPortForTest(
          fakePort,
          closePort: (address) async {
            closeCalls++;
            fakePort.markClosed();
            return true;
          },
          writerFactory: (_) {
            final index = writerCount++;
            return index == 0
                ? _DelayedCloseSerialWriter(handle, closeGate)
                : SerialWriter.withCommandHandler(handle);
          },
          readerFactory: (_) => reader,
          configFactory: _FakeConfig.new,
        );
        addTearDown(() async {
          if (!releaseActive.isCompleted) releaseActive.complete();
          if (!closeGate.isCompleted) closeGate.complete();
          await transport.dispose();
        });
        await transport.connect();
        final guardedTransport = transport as GuardedSerialTransport;

        final ordinary = transport.writeCommand('<N>');
        await activeEntered.future;
        var guardCalls = 0;
        final guarded = guardedTransport
            .writeCommandGuarded('<A>17', beforeDispatch: () => guardCalls++)
            .then<Object?>((_) => null, onError: (Object error) => error);
        await pumpEventQueue();
        expect(guardCalls, 0);

        final disconnect = transport.disconnect();
        await pumpEventQueue();
        releaseActive.complete();
        await ordinary;
        expect(
          await guarded,
          isA<SerialGuardedWriteCancelledException>(),
          reason: 'DESKTOP_HANDOFF_LIFETIME_CHANGE_REJECTS_STALE_START',
        );
        expect(
          guardCalls,
          0,
          reason: 'DESKTOP_HANDOFF_SKIPS_DEVICE_CALLBACK_ON_STALE_LIFETIME',
        );
        expect(writes, ['<N>\n'], reason: 'DESKTOP_HANDOFF_ZERO_STALE_WIRE');

        closeGate.complete();
        await disconnect;
        expect(
          await transport.connectionState.first,
          ConnectionState.disconnected,
        );
        await transport.connect();
        expect(closeCalls, 1, reason: 'DESKTOP_HANDOFF_NO_STALE_DISCONNECT');

        var controlCalls = 0;
        await guardedTransport.writeCommandGuarded(
          '<A>18',
          beforeDispatch: () => controlCalls++,
        );
        expect(controlCalls, 1);
        expect(writes, ['<N>\n', '<A>18\n']);
      },
    );

    test('desktop ACK rechecks lifetime and rejects stale success', () async {
      final fakePort = _FakeDesktopPort();
      final reader = _FakeReader(fakePort);
      final writes = <String>[];
      late final SerialTransport transport;
      Future<void>? disconnect;
      var closeCalls = 0;
      transport = createDesktopSerialPortForTest(
        fakePort,
        closePort: (address) async {
          closeCalls++;
          fakePort.markClosed();
          return true;
        },
        writerFactory: (_) => SerialWriter.withCommandHandler((bytes) async {
          final text = utf8.decode(bytes);
          writes.add(text);
          if (text == '<A>17\n') {
            disconnect = transport.disconnect();
          }
        }),
        readerFactory: (_) => reader,
        configFactory: _FakeConfig.new,
      );
      addTearDown(() async {
        await transport.dispose();
      });
      await transport.connect();
      final guardedTransport = transport as GuardedSerialTransport;

      var guardCalls = 0;
      final outcome = await guardedTransport
          .writeCommandGuarded('<A>17', beforeDispatch: () => guardCalls++)
          .then<Object?>((_) => null, onError: (Object error) => error);
      expect(
        outcome,
        isA<SerialGuardedWriteCancelledException>(),
        reason: 'DESKTOP_ACK_LIFETIME_CHANGE_REJECTS_SUCCESS',
      );
      expect(guardCalls, 1);
      expect(writes, ['<A>17\n']);
      await disconnect;

      await transport.connect();
      await guardedTransport.writeCommandGuarded(
        '<A>18',
        beforeDispatch: () {},
      );
      expect(writes, ['<A>17\n', '<A>18\n']);
      expect(closeCalls, 1);
    });

    test('desktop guarded stall is typed, disconnects and preserves ordinary failure', () async {
      final fakePort = _FakeDesktopPort();
      final reader = _FakeReader(fakePort);
      final writes = <String>[];
      Object? nextWriteError;
      var closeCalls = 0;
      final transport = createDesktopSerialPortForTest(
        fakePort,
        closePort: (address) async {
          closeCalls++;
          fakePort.markClosed();
          return true;
        },
        writerFactory: (_) => _FakeStallSerialWriter(
          () => nextWriteError,
          onWrite: (bytes) => writes.add(utf8.decode(bytes)),
        ),
        readerFactory: (_) => reader,
        configFactory: _FakeConfig.new,
      );
      addTearDown(transport.dispose);
      await transport.connect();
      final guardedTransport = transport as GuardedSerialTransport;

      nextWriteError = SerialWriteStalledException(
        'Serial write stalled (0 bytes in 500ms)',
      );
      var guardCalls = 0;
      final stallOutcome = await guardedTransport
          .writeCommandGuarded('<B>17', beforeDispatch: () => guardCalls++)
          .then<Object?>((_) => null, onError: (Object error) => error);
      expect(
        stallOutcome,
        isA<SerialWriteStalledException>(),
        reason: 'DESKTOP_GUARDED_STALL_TYPED',
      );
      expect(
        stallOutcome,
        isA<StateError>(),
        reason: 'DESKTOP_GUARDED_STALL_ORDINARY_CONTRACT',
      );
      expect(guardCalls, 1);
      expect(writes, [
        '<B>17\n',
      ], reason: 'DESKTOP_GUARDED_STALL_SINGLE_SUBMIT');
      expect(closeCalls, 1, reason: 'DESKTOP_GUARDED_STALL_DISCONNECTS');
      expect(
        await transport.connectionState.first,
        ConnectionState.disconnected,
        reason: 'DESKTOP_GUARDED_STALL_DISCONNECTED',
      );

      await transport.connect();
      nextWriteError = const SerialPortError('native write failed', 5);
      final ordinaryOutcome = await transport
          .writeCommand('<N>')
          .then<Object?>((_) => null, onError: (Object error) => error);
      expect(
        ordinaryOutcome,
        isA<SerialPortError>(),
        reason: 'DESKTOP_NATIVE_ERROR_ORDINARY',
      );
      expect(
        ordinaryOutcome,
        isNot(isA<SerialWriteStalledException>()),
        reason: 'DESKTOP_NATIVE_ERROR_NOT_STALL',
      );
      expect(closeCalls, 2, reason: 'DESKTOP_NATIVE_ERROR_CLEANUP_DISCONNECTS');
    });
  });
}
