import 'dart:async';

import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';

import 'plugin_ble_registry.dart';
import 'plugin_ble_session.dart';
import 'plugin_bound_sensor.dart';
import 'plugin_device_service.dart';
import 'plugin_manifest.dart';
import 'plugin_grinder.dart';
import 'plugin_scale.dart';

class PluginBleBinding {
  final PluginBleRegistry registry;
  final DeviceOperationAdmission admission;
  final PluginBleDriver driver;
  final String physicalId;
  final String handle;
  final BLETransport Function() createTransport;
  final bool Function() admit;
  final bool Function() runtimeAlive;
  final PluginDeviceInvoker invokeHandler;
  final Future<void> Function(Map<String, dynamic>) eventSink;
  final Duration invocationTimeout;
  late final PluginDeviceAdapter device;
  PluginBleSession? _session;
  PluginBleSession? _handedOffSession;
  String? _domainSession;
  String? _preparedDomainSession;
  bool _disposed = false;
  Future<void>? _disposal;

  PluginBleBinding({
    required this.registry,
    required this.admission,
    required this.driver,
    required this.physicalId,
    required this.handle,
    required this.createTransport,
    required this.admit,
    required this.runtimeAlive,
    required this.invokeHandler,
    required this.eventSink,
    required this.invocationTimeout,
    required String name,
    required Map<String, dynamic> definition,
  }) {
    final publicId =
        'plugin:${driver.pluginId}:${driver.declaration.id}:$physicalId';
    device = switch (driver.declaration.type) {
      PluginDriverType.sensor => PluginBoundSensor(
        pluginId: driver.pluginId,
        surfaces: driver.declaration.surfaces,
        deviceId: publicId,
        name: name,
        invoke: invoke,
        admission: admission,
        transportType: TransportType.ble,
        prepareConnection: prepareConnection,
        onSessionDisposed: _cancelPreparedSession,
        onReady: () => _session!.markReady(),
        invocationTimeout: invocationTimeout,
        definition: definition,
      ),
      PluginDriverType.scale => PluginScale(
        pluginId: driver.pluginId,
        surfaces: driver.declaration.surfaces,
        deviceId: publicId,
        name: name,
        invoke: invoke,
        admission: admission,
        transportType: TransportType.ble,
        prepareConnection: prepareConnection,
        onSessionDisposed: _cancelPreparedSession,
        onReady: () => _session!.markReady(),
        invocationTimeout: invocationTimeout,
        capabilities: driver.declaration.capabilities,
      ),
      PluginDriverType.grinder => PluginGrinder(
        deviceId: publicId,
        name: name,
        invoke: invoke,
        admission: admission,
        transportType: TransportType.ble,
        prepareConnection: prepareConnection,
        onSessionDisposed: _cancelPreparedSession,
        onReady: () => _session!.markReady(),
        invocationTimeout: invocationTimeout,
        capabilities: driver.declaration.grinderCapabilities,
        observations: driver.declaration.grinderObservations,
        controls: driver.declaration.controls,
        surfaces: driver.declaration.surfaces,
        pluginId: driver.pluginId,
      ),
    };
  }

  bool get occupied =>
      _session != null && _session!.state != PluginBleSessionState.closed;

  Future<void> prepareConnection(String domainSession) async {
    if (_disposed || !registry.isCurrent(driver) || !runtimeAlive()) {
      throw const PluginBleException('stale_session', 'BLE binding retired');
    }
    if (occupied) {
      throw const PluginBleException(
        'resource_limit',
        'BLE teardown is pending',
      );
    }
    if (!admit()) {
      throw const PluginBleException('stale_session', 'BLE ownership changed');
    }
    final PluginBleClaim claim;
    try {
      claim = registry.reserve(driver, physicalId);
    } on StateError catch (error) {
      throw PluginBleException('resource_limit', error.message);
    }
    final PluginBleSession session;
    try {
      session = PluginBleSession(
        transport: createTransport(),
        authorized: () => registry.isCurrent(driver),
        runtimeAlive: runtimeAlive,
        cleanupTimeout: invocationTimeout,
        eventSink: (event) async {
          if (event['type'] == 'disconnect') {
            final domainSession = _domainSession;
            if (domainSession != null) {
              device.reportDisconnected(session: domainSession);
            }
          }
          await eventSink(event);
        },
      );
    } catch (_) {
      registry.release(claim);
      rethrow;
    }
    _session = session;
    _handedOffSession = null;
    _preparedDomainSession = domainSession;
    unawaited(session.closed.then((_) => registry.release(claim)));
    await session.connect();
  }

  void _cancelPreparedSession(String domainSession) {
    if (_preparedDomainSession != domainSession) return;
    _preparedDomainSession = null;
    _disposed = true;
    final session = _session;
    if (session != null) unawaited(session.retire());
  }

  void revoke() => _session?.revoke();

  Future<Map<String, dynamic>> invoke(
    PluginDeviceOperation operation,
    Map<String, dynamic> payload,
  ) async {
    if (operation == PluginDeviceOperation.disconnect) {
      final session = _session;
      final handedOff = identical(_handedOffSession, session);
      _handedOffSession = null;
      _domainSession = null;
      _preparedDomainSession = null;
      if (session != null) {
        await session.retire(
          cleanup: handedOff
              ? (authority) async {
                  await invokeHandler(operation, {'gattSession': authority});
                }
              : null,
        );
        await session.closed.timeout(invocationTimeout);
      }
      return const {};
    }
    if (_disposed || !registry.isCurrent(driver) || !runtimeAlive()) {
      throw const PluginBleException('stale_session', 'BLE binding retired');
    }
    if (operation == PluginDeviceOperation.connect) {
      final session = _session;
      if (session == null ||
          session.state != PluginBleSessionState.initializing ||
          _preparedDomainSession != payload['session']) {
        throw const PluginBleException(
          'stale_session',
          'BLE session was not prepared',
        );
      }
      _preparedDomainSession = null;
      _domainSession = payload['session'] as String;
      _handedOffSession = session;
      session.markHandedOff();
      try {
        return await invokeHandler(operation, {
          ...payload,
          'gattSession': session.id,
        });
      } catch (_) {
        await session.retire();
        rethrow;
      }
    }
    final session = _session;
    if (session == null || session.state != PluginBleSessionState.ready) {
      throw const PluginBleException(
        'stale_session',
        'BLE device is not ready',
      );
    }
    final result = await invokeHandler(operation, payload);
    if (!identical(_session, session) || !session.acceptsPublications) {
      throw const PluginBleException('stale_session', 'BLE command retired');
    }
    return result;
  }

  Future<Object?> call(
    String authority,
    String operation,
    Map<String, dynamic> args,
  ) => callWithSettlement(authority, operation, args).result;

  ({Future<Object?> result, Future<void> settlement}) callWithSettlement(
    String authority,
    String operation,
    Map<String, dynamic> args,
  ) {
    final session = _session;
    if (session == null) {
      throw const PluginBleException('stale_session', 'Unknown BLE session');
    }
    return session.callWithSettlement(authority, operation, args);
  }

  void publish(
    Map<String, dynamic> snapshot,
    String? domainSession, {
    String? sample,
  }) {
    _checkPublication(domainSession);
    validatePluginDevicePayload(snapshot, 'Plugin device snapshot');
    final timestamp = sample == null ? null : _session!.consumeSample(sample);
    final target = device;
    if (target is PluginScale) {
      target.publish(snapshot, session: domainSession, timestamp: timestamp);
    } else {
      target.publish(snapshot, session: domainSession);
    }
  }

  void publishInfo(Map<String, dynamic> info, String? domainSession) {
    _checkPublication(domainSession);
    validatePluginDevicePayload(
      info,
      'Plugin device info',
      sizeErrorCode: 'resource_limit',
    );
    device.publishInfo(info, session: domainSession);
  }

  void reportDisconnected(String? domainSession) {
    _checkPublication(domainSession);
    device.reportDisconnected(session: domainSession);
  }

  void _checkPublication(String? domainSession) {
    if (domainSession == null ||
        domainSession != _domainSession ||
        _session?.acceptsPublications != true) {
      throw const PluginBleException(
        'stale_session',
        'BLE publication retired',
      );
    }
  }

  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    try {
      await device.disconnect();
    } finally {
      await device.dispose();
    }
  }
}
