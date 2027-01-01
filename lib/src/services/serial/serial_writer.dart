import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';

import 'utils.dart';

typedef SerialWriteHandler = Future<void> Function(Uint8List command);

class SerialWriter {
  static const _serialWriteStalledMarker = 'serial-write-stalled';
  static const _maxPendingWrites = 32;
  static const _maxPendingBytes = 65536;
  static const _maxGuardedWrites = 2;
  static const _maxGuardedBytes = 512;
  static const _writeTimeoutMs = 500;

  final _messages = ReceivePort();
  final _ready = Completer<void>();
  final _exited = Completer<void>();
  final _pending = <int, (Completer<void>, int)>{};
  final _deferredOrdinary =
      <({int id, Uint8List bytes, Completer<void> done})>[];
  final _guarded =
      <
        ({
          int id,
          Uint8List bytes,
          void Function() beforeDispatch,
          Completer<void> done,
        })
      >[];
  void Function(Object?)? _send;
  var _nextId = 0;
  var _pendingBytes = 0;
  var _guardedBytes = 0;
  bool _closing = false;

  SerialWriter(SerialPort port) {
    _ready.future.ignore();
    _messages.listen(_receive);
    _start(port.address);
  }

  @visibleForTesting
  SerialWriter.withCommandHandler(SerialWriteHandler handler) {
    _ready.future.ignore();
    final inbox = StreamController<Object?>();
    _send = inbox.add;
    _ready.complete();
    unawaited(_pumpInProcess(handler, inbox));
  }

  Future<void> _pumpInProcess(
    SerialWriteHandler handler,
    StreamController<Object?> inbox,
  ) async {
    try {
      await for (final message in inbox.stream) {
        if (message == null) break;
        final (id, bytes) = message as (int, Uint8List);
        try {
          await handler(bytes);
          _receive((id, null, null));
        } catch (error, stack) {
          _receive((id, error, stack));
          break;
        }
      }
    } finally {
      await inbox.close();
      _receive(null);
    }
  }

  Future<void> _start(int address) async {
    try {
      await Isolate.spawn(
        _run,
        (address, _messages.sendPort),
        debugName: 'SerialWriter',
        onExit: _messages.sendPort,
        onError: _messages.sendPort,
      );
    } catch (error, stack) {
      _ready.completeError(error, stack);
      _failAll(error, stack);
      _messages.close();
      _exited.complete();
    }
  }

  Future<void> write(Uint8List bytes) async {
    if (_closing || _exited.isCompleted) {
      throw StateError('Serial writer is closed');
    }
    if (_pending.length + _deferredOrdinary.length >= _maxPendingWrites ||
        _pendingBytes + bytes.length > _maxPendingBytes) {
      throw StateError('Serial write queue is full');
    }
    final id = _nextId++;
    final done = Completer<void>();
    final copy = Uint8List.fromList(bytes);
    _pendingBytes += copy.length;
    if (_guarded.isNotEmpty || _deferredOrdinary.isNotEmpty) {
      _deferredOrdinary.add((id: id, bytes: copy, done: done));
      return done.future;
    }
    _pending[id] = (done, copy.length);
    _ready.future.then(
      (_) => _send?.call((id, copy)),
      onError: (Object _, StackTrace _) {},
    );
    return done.future;
  }

  Future<void> writeGuarded(
    Uint8List bytes, {
    required void Function() beforeDispatch,
  }) {
    if (_closing || _exited.isCompleted) {
      return Future.error(
        const SerialGuardedWriteCancelledException('Serial writer is closed'),
      );
    }
    if (_guarded.length >= _maxGuardedWrites ||
        _guardedBytes + bytes.length > _maxGuardedBytes) {
      return Future.error(const SerialGuardedWriteQueueFullException());
    }
    final id = _nextId++;
    final done = Completer<void>();
    final copy = Uint8List.fromList(bytes);
    _guarded.add((
      id: id,
      bytes: copy,
      beforeDispatch: beforeDispatch,
      done: done,
    ));
    _guardedBytes += copy.length;
    _dispatchGuarded();
    return done.future;
  }

  Future<void> close() {
    if (!_closing) {
      _closing = true;
      final pendingGuarded = List.of(_guarded);
      _guarded.clear();
      const error = SerialGuardedWriteCancelledException(
        'Serial writer is closed',
      );
      for (final entry in pendingGuarded) {
        _guardedBytes -= entry.bytes.length;
        entry.done.completeError(error, StackTrace.current);
      }
      _ready.future.then(
        (_) => _send?.call(null),
        onError: (Object _, StackTrace _) {},
      );
    }
    return _exited.future;
  }

  void _receive(dynamic message) {
    if (message is SendPort) {
      _send = message.send;
      _ready.complete();
      _dispatchGuarded();
    } else if (message is (int, Object?, StackTrace?)) {
      final pending = _pending.remove(message.$1);
      if (pending == null) return;
      _pendingBytes -= pending.$2;
      if (message.$2 == null) {
        pending.$1.complete();
        _dispatchGuarded();
      } else {
        final error = message.$2 == _serialWriteStalledMarker
            ? SerialWriteStalledException(
                'Serial write stalled (0 bytes in ${_writeTimeoutMs}ms)',
              )
            : message.$2!;
        pending.$1.completeError(error, message.$3);
      }
    } else if (message is List) {
      _failAll(
        StateError('${message[0]}'),
        StackTrace.fromString('${message[1]}'),
      );
    } else if (message == null) {
      final error = StateError('Serial writer stopped');
      if (!_ready.isCompleted) _ready.completeError(error);
      _failAll(error, StackTrace.current);
      _messages.close();
      _exited.complete();
    }
  }

  void _dispatchGuarded() {
    final send = _send;
    if (_closing ||
        _exited.isCompleted ||
        !_ready.isCompleted ||
        send == null ||
        _pending.isNotEmpty) {
      return;
    }
    while (_guarded.isNotEmpty &&
        !_closing &&
        !_exited.isCompleted &&
        _ready.isCompleted) {
      final entry = _guarded.removeAt(0);
      _guardedBytes -= entry.bytes.length;
      try {
        entry.beforeDispatch();
      } catch (error, stack) {
        entry.done.completeError(error, stack);
        continue;
      }
      if (_closing || _exited.isCompleted || !_ready.isCompleted) {
        entry.done.completeError(
          const SerialGuardedWriteCancelledException('Serial writer is closed'),
          StackTrace.current,
        );
        continue;
      }
      final id = entry.id;
      _pending[id] = (entry.done, entry.bytes.length);
      _pendingBytes += entry.bytes.length;
      send((id, entry.bytes));
      return;
    }
    if (_closing || _exited.isCompleted || !_ready.isCompleted) return;
    if (_deferredOrdinary.isEmpty) return;
    final deferred = List.of(_deferredOrdinary);
    _deferredOrdinary.clear();
    for (final entry in deferred) {
      _pending[entry.id] = (entry.done, entry.bytes.length);
      send((entry.id, entry.bytes));
    }
  }

  void _failAll(Object error, StackTrace stack) {
    for (final (done, _) in _pending.values) {
      done.completeError(error, stack);
    }
    _pending.clear();
    for (final entry in _deferredOrdinary) {
      entry.done.completeError(error, stack);
    }
    _deferredOrdinary.clear();
    for (final entry in _guarded) {
      entry.done.completeError(error, stack);
    }
    _guarded.clear();
    _guardedBytes = 0;
    _pendingBytes = 0;
  }

  static Future<void> _run((int, SendPort) args) async {
    final port = SerialPort.fromAddress(args.$1);
    final commands = ReceivePort();
    args.$2.send(commands.sendPort);
    try {
      await for (final message in commands) {
        if (message == null) break;
        final (id, bytes) = message as (int, Uint8List);
        try {
          await _write(port, bytes);
          args.$2.send((id, null, null));
        } catch (error, stack) {
          args.$2.send((
            id,
            error is SerialWriteStalledException
                ? _serialWriteStalledMarker
                : error,
            stack,
          ));
          break;
        }
      }
    } finally {
      commands.close();
    }
  }

  @visibleForTesting
  static Future<void> writeToPort(SerialPort port, Uint8List command) =>
      _write(port, command);

  static Future<void> _write(SerialPort port, Uint8List command) async {
    var offset = 0;
    while (offset < command.length) {
      final chunk = offset == 0
          ? command
          : Uint8List.sublistView(command, offset);
      final written = await port.write(chunk, timeout: _writeTimeoutMs);
      if (written < 0) {
        throw StateError('Serial write failed: ${SerialPort.lastError}');
      }
      if (written == 0) {
        throw SerialWriteStalledException(
          'Serial write stalled (0 bytes in ${_writeTimeoutMs}ms)',
        );
      }
      offset += written;
    }
    await drainWithTimeout(bytesToWrite: () => port.bytesToWrite);
    if (Platform.isLinux || Platform.isMacOS) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }
}
