import 'dart:typed_data';

import 'package:logging/logging.dart';

final _log = Logger('SerialUtils');

final _hdsRegex = RegExp(r'\d+ Weight: .*');
const int _hdsSignatureLength = 6;

bool _isHdsSignatureAt(List<int> bytes, int offset) =>
    bytes[offset] == 0x03 &&
    bytes[offset + 1] == 0xCE &&
    bytes[offset + 4] == 0x00 &&
    bytes[offset + 5] == 0x00;

bool _containsHdsSignature(List<Uint8List> captures) {
  final window = <int>[];
  for (final capture in captures) {
    for (var i = 0; i < capture.length; i++) {
      window.add(capture[i]);
      if (window.length < _hdsSignatureLength) continue;
      if (_isHdsSignatureAt(window, 0)) return true;
      window.removeAt(0);
    }
  }
  return false;
}

bool isDecentScale(List<String> messages, List<Uint8List> captures) {
  _log.finer("is HDS: checking ${messages.length}, $messages");
  return _containsHdsSignature(captures) ||
      messages.any((t) => _hdsRegex.hasMatch(t));
}

const _sbNumber = r'(?:[+-]?(?:nan|inf(?:inity)?)|[+-]?[0-9]*[.]?[0-9]+)';
final _sbRegex = RegExp(
  '^\\d+\\s+$_sbNumber\\s+$_sbNumber\\s+$_sbNumber\\s+$_sbNumber${r'(?=\s|$)'}',
  caseSensitive: false,
);
bool isSensorBasket(List<String> messages) {
  return messages.any((t) => _sbRegex.hasMatch(t));
}

bool isDE1(List<String> data, List<int> bytes) {
  _log.finer("figuring out $data");
  return data.any((e) => e.startsWith("[M]"));
}

bool serialProbeAllowsProductName(String? productName) {
  if (productName == null || productName.contains('Serial')) return true;
  return const {'DE1', 'Bengle', 'Half Decent Scale'}.contains(productName);
}

Future<void> drainWithTimeout({
  required int Function() bytesToWrite,
  Duration timeout = const Duration(milliseconds: 200),
  Duration pollInterval = const Duration(milliseconds: 5),
  Future<void> Function(Duration)? sleep,
}) async {
  final sleepFn = sleep ?? Future<void>.delayed;
  final maxPolls = pollInterval.inMicroseconds <= 0
      ? 0
      : (timeout.inMicroseconds / pollInterval.inMicroseconds).ceil();
  for (var i = 0; i < maxPolls; i++) {
    if (bytesToWrite() <= 0) return;
    await sleepFn(pollInterval);
  }
}

String? computeUsbStableId({
  int? vid,
  int? pid,
  String? serial,
  int? interfaceNumber,
}) {
  if (vid == null || pid == null) return null;
  final s = (serial != null && serial.isNotEmpty) ? serial : 'unknown';
  final id = 'usb-${vid.toRadixString(16)}-${pid.toRadixString(16)}-$s';
  if (interfaceNumber == null || interfaceNumber <= 0) return id;
  return '$id-if${interfaceNumber.toRadixString(16).padLeft(2, '0')}';
}

String? computeUsbAttachmentId({
  int? vid,
  int? pid,
  String? serial,
  int? physicalId,
  int? interfaceNumber,
}) {
  final normalizedSerial = serial?.trim();
  final stable = computeUsbStableId(
    vid: vid,
    pid: pid,
    serial: normalizedSerial?.isNotEmpty == true ? normalizedSerial : null,
    interfaceNumber: interfaceNumber,
  );
  if (stable == null) {
    if (physicalId == null) return null;
    final base = 'usb-session-$physicalId';
    return interfaceNumber == null || interfaceNumber <= 0
        ? base
        : '$base-if${interfaceNumber.toRadixString(16).padLeft(2, '0')}';
  }
  if (normalizedSerial?.isNotEmpty == true || physicalId == null) return stable;
  return '$stable-$physicalId';
}

/// Strips a trailing `-ifNN` (optionally followed by a physical-instance
/// `-<deviceId>`) suffix from a USB stable ID, so a composite device's
/// machine and tap logical IDs map back to one physical device. IDs without
/// a suffix are returned unchanged.
String withoutUsbInterfaceSuffix(String stableId) {
  final match = RegExp(r'-if[0-9a-fA-F]+(?:-[0-9]+)?$').firstMatch(stableId);
  return match == null ? stableId : stableId.substring(0, match.start);
}
