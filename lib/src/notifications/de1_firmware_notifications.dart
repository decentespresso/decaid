import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';

import '../controllers/de1_controller.dart';
import '../models/device/bengle_interface.dart';
import '../models/device/de1_interface.dart';
import '../models/device/device_implementation.dart';
import '../models/device/impl/de1/de1.models.dart';
import '../models/device/impl/de1/unified_de1/unified_de1.dart';
import 'native_notification.dart';
import 'notification_center.dart';

class De1FirmwareNotifications {
  De1FirmwareNotifications({
    required this.center,
    required this.de1Controller,
  }) {
    _subscription = de1Controller.de1.listen(
      _onDe1,
      onError: (Object error, StackTrace stackTrace) {
        _log.warning('DE1 connection observation failed', error, stackTrace);
      },
    );
  }

  static const sourceId = NotificationCenter.de1FirmwareSourceId;
  static const _affectedBelowBuild = 1337;
  static const _maxSerial = 0x7fffffff;
  static const _message =
      'Your DE1 is running firmware older than 1337. Older firmware can '
      'occasionally skip the first profile step, and the bundled profiles no '
      'longer include the workaround. Update your DE1 to firmware 1358 or '
      'newer.';
  static final Logger _log = Logger('De1FirmwareNotifications');
  static final RegExp _serialPattern = RegExp(r'^[1-9][0-9]{0,9}$');
  static final RegExp _buildPattern = RegExp(r'^[1-9][0-9]*$');

  final NotificationCenter center;
  final De1Controller de1Controller;
  late final StreamSubscription<De1Interface?> _subscription;
  De1Interface? _desiredMachine;
  String? _desiredToken;
  int _desiredControllerGeneration = 0;
  bool _disposed = false;

  Future<void> get settled async {
    await Future<void>.delayed(Duration.zero);
    await center.settled;
  }

  void _onDe1(De1Interface? machine) {
    if (_disposed) return;
    final reported = machine == null ? null : _reported(machine);
    final affected = reported != null && reported.build < _affectedBelowBuild;
    final token = affected ? reported.token : null;
    _desiredToken = token;
    _desiredMachine = machine;
    _desiredControllerGeneration = de1Controller.connectionGeneration;
    final notice = token == null
        ? null
        : NativeNotification(
            namespace: NotificationNamespace.host,
            sourceId: sourceId,
            sourceName: 'Decaid',
            id: token,
            message: _message,
          );
    unawaited(
      center
          .syncDe1FirmwareNotice(
            notice,
            isCurrent: () => _isCurrent(token, machine),
          )
          .catchError((Object error, StackTrace stackTrace) {
            _log.warning(
              'Could not update the DE1 firmware notification',
              error,
              stackTrace,
            );
          }),
    );
  }

  bool _isCurrent(String? token, De1Interface? machine) =>
      !_disposed &&
      _desiredToken == token &&
      identical(_desiredMachine, machine) &&
      identical(de1Controller.connectedDe1OrNull, machine) &&
      de1Controller.connectionGeneration == _desiredControllerGeneration;

  ({String token, int build})? _reported(De1Interface machine) {
    try {
      if (machine is! UnifiedDe1) return null;
      if (machine is BengleInterface) return null;
      if (machine.implementation != DeviceImplementation.unifiedDe1) {
        return null;
      }
      final modelValue = machine.rawModelValue;
      if (modelValue == null) return null;
      final model = DecentMachineModel.fromInt(modelValue);
      if (model == DecentMachineModel.Unknown ||
          model == DecentMachineModel.Bengle) {
        return null;
      }
      final serial = machine.rawMachineInfo.serialNumber;
      if (!_serialPattern.hasMatch(serial)) return null;
      final serialValue = int.tryParse(serial);
      if (serialValue == null || serialValue > _maxSerial) return null;
      final buildValue = machine.rawMachineInfo.version;
      if (!_buildPattern.hasMatch(buildValue)) return null;
      final build = int.tryParse(buildValue);
      if (build == null) return null;
      return (token: _tokenFor(serialValue), build: build);
    } catch (error, stackTrace) {
      _log.warning('Could not read DE1 reported identity', error, stackTrace);
      return null;
    }
  }

  String _tokenFor(int serial) {
    final digest = sha256.convert(utf8.encode('de1-firmware:$serial'));
    return 'de1-$digest';
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription.cancel();
    await center.settled;
  }
}
