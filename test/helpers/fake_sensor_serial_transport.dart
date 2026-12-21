import 'dart:async';
import 'dart:typed_data';

import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:rxdart/rxdart.dart';

class FakeSensorSerialTransport implements SerialTransport {
  FakeSensorSerialTransport({
    this.id = 'fake-sensor-serial',
    this.name = 'Fake Sensor Serial',
  }) {
    _readStream = _GatedStream(_read.stream, _readGate);
  }

  @override
  final String id;

  @override
  final String name;

  StreamController<String> _read = StreamController<String>.broadcast();
  late _GatedStream<String> _readStream;

  final BehaviorSubject<ConnectionState> _connection = BehaviorSubject.seeded(
    ConnectionState.discovered,
  );
  late final _GatedStream<ConnectionState> _connectionStateStream =
      _GatedStream(_connection.stream, _connectionStateGate);

  final _SubscriptionGate _readGate = _SubscriptionGate();
  final _SubscriptionGate _connectionStateGate = _SubscriptionGate();

  final Completer<void> _connectStarted = Completer<void>();
  Completer<void>? _connectGate;
  Completer<void>? _disconnectGate;
  int _connectionRevision = 0;
  Object? _connectFailure;

  final List<String> writes = [];
  int connectCalls = 0;
  int disconnectCalls = 0;

  int get activeReadSubscriptions => _readGate.active;
  int get activeConnectionStateSubscriptions => _connectionStateGate.active;

  List<CapturedStreamHandlers<String>> get capturedReadHandlers =>
      _readStream.capturedHandlers;

  List<CapturedStreamHandlers<ConnectionState>>
  get capturedConnectionStateHandlers =>
      _connectionStateStream.capturedHandlers;

  @override
  TransportType get transportType => TransportType.serial;

  @override
  Stream<ConnectionState> get connectionState => _connectionStateStream;

  @override
  Stream<String> get readStream => _readStream;

  @override
  Stream<Uint8List> get rawStream => const Stream.empty();

  @override
  Future<void> connect() async {
    connectCalls++;
    if (!_connectStarted.isCompleted) _connectStarted.complete();
    final failure = _connectFailure;
    if (failure != null) {
      _connectFailure = null;
      _emitConnection(ConnectionState.disconnected);
      throw failure;
    }
    final revision = _connectionRevision;
    final gate = _connectGate;
    _emitConnection(ConnectionState.connecting);
    if (gate != null) await gate.future;
    if (revision != _connectionRevision) {
      throw StateError('Serial connection cancelled');
    }
    if (_read.isClosed) {
      _read = StreamController<String>.broadcast();
      _readStream = _GatedStream(_read.stream, _readGate);
    }
    _emitConnection(ConnectionState.connected);
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    dropTransportConnection();
    final gate = _disconnectGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> writeCommand(String command) async {
    writes.add(command);
  }

  @override
  Future<void> writeHexCommand(Uint8List command) async {}

  void injectSerial(String chunk) => _read.add(chunk);

  void failSerial(Object error) => _read.addError(error);

  Future<void> closeSerial() => _read.close();

  void dropTransportConnection() {
    _connectionRevision++;
    _emitConnection(ConnectionState.disconnected);
  }

  void reportTransportDisconnected() =>
      _emitConnection(ConnectionState.disconnected);

  void failNextConnect(Object error) => _connectFailure = error;

  Future<void> get connectStarted => _connectStarted.future;

  void holdConnect() => _connectGate = Completer<void>();

  void releaseConnect() {
    final gate = _connectGate;
    _connectGate = null;
    gate?.complete();
  }

  void holdDisconnect() => _disconnectGate = Completer<void>();

  void releaseDisconnect() {
    final gate = _disconnectGate;
    _disconnectGate = null;
    gate?.complete();
  }

  void holdReadCancel() => _readGate.hold();

  void releaseReadCancel() => _readGate.release();

  void holdConnectionStateCancel() => _connectionStateGate.hold();

  void releaseConnectionStateCancel() => _connectionStateGate.release();

  void _emitConnection(ConnectionState state) {
    if (!_connection.isClosed) _connection.add(state);
  }

  @override
  Future<void> dispose() async {
    await _connection.close();
    await _read.close();
  }
}

class _SubscriptionGate {
  int active = 0;
  Completer<void>? _hold;

  Future<void>? get pending => _hold?.future;

  void hold() => _hold = Completer<void>();

  void release() {
    final hold = _hold;
    _hold = null;
    hold?.complete();
  }
}

class CapturedStreamHandlers<T> {
  CapturedStreamHandlers(this.onData, this.onError, this.onDone);

  final void Function(T data)? onData;
  final Function? onError;
  final void Function()? onDone;

  void deliverData(T data) => onData?.call(data);

  void deliverError(Object error) {
    final handler = onError;
    if (handler == null) return;
    if (handler is void Function(Object, StackTrace)) {
      handler(error, StackTrace.current);
    } else if (handler is void Function(Object)) {
      handler(error);
    } else {
      throw ArgumentError.value(handler, 'onError', 'unsupported arity');
    }
  }

  void deliverDone() => onDone?.call();
}

class _GatedStream<T> extends Stream<T> {
  _GatedStream(this._source, this._gate);

  final Stream<T> _source;
  final _SubscriptionGate _gate;
  final List<CapturedStreamHandlers<T>> capturedHandlers = [];

  @override
  bool get isBroadcast => true;

  @override
  StreamSubscription<T> listen(
    void Function(T event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    capturedHandlers.add(CapturedStreamHandlers<T>(onData, onError, onDone));
    final subscription = _source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    _gate.active++;
    return _GatedSubscription<T>(subscription, _gate);
  }
}

class _GatedSubscription<T> implements StreamSubscription<T> {
  _GatedSubscription(this._inner, this._gate);

  final StreamSubscription<T> _inner;
  final _SubscriptionGate _gate;
  bool _cancelled = false;

  @override
  Future<void> cancel() async {
    if (_cancelled) return;
    final pending = _gate.pending;
    if (pending != null) await pending;
    if (_cancelled) return;
    _cancelled = true;
    _gate.active--;
    await _inner.cancel();
  }

  @override
  void onData(void Function(T data)? handleData) => _inner.onData(handleData);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();

  @override
  bool get isPaused => _inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture(futureValue);
}
