import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/services/serial/utils.dart';

final _serialReconcileLog = Logger('Serial reconcile');

final _serialAliasPattern = RegExp(r'^(?:cu|tty)\.(.+)$');

class SerialPortMetadata {
  final String path;
  final String name;
  final String transport;
  final String? productName;
  final int? vid;
  final int? pid;
  final String? serial;
  final int? interfaceNumber;

  const SerialPortMetadata({
    required this.path,
    required this.name,
    required this.transport,
    this.productName,
    this.vid,
    this.pid,
    this.serial,
    this.interfaceNumber,
  });

  String get canonicalId =>
      computeUsbStableId(
        vid: vid,
        pid: pid,
        serial: serial,
        interfaceNumber: interfaceNumber,
      ) ??
      'serial-${path.split('/').last}';

  Set<String> get acceptedIds => {canonicalId, ...desktopSerialLegacyIds(path)};
}

Set<String> desktopSerialLegacyIds(String portPath) {
  final basename = portPath.split('/').last;
  final match = _serialAliasPattern.firstMatch(basename);
  if (match == null) return {'serial-$basename'};
  final suffix = match.group(1)!;
  return {'serial-cu.$suffix', 'serial-tty.$suffix'};
}

bool serialLegacyIdMatchesOwnPath(String rememberedId, String portPath) {
  final match = RegExp(r'^serial-(cu|tty)\.(.+)$').firstMatch(rememberedId);
  if (match == null) return true;
  return _basename(portPath) == '${match.group(1)!}.${match.group(2)!}';
}

List<SerialPortMetadata> dedupeSerialCandidates(
  List<SerialPortMetadata> candidates,
) {
  final aliasIndexes = <String, List<int>>{};
  final merged = <SerialPortMetadata>[];
  for (final candidate in candidates) {
    final aliasMatch = _serialAliasPattern.firstMatch(
      _basename(candidate.path),
    );
    if (aliasMatch == null) {
      merged.add(candidate);
      continue;
    }
    final alias = aliasMatch.group(1)!;
    final existingIndexes = aliasIndexes.putIfAbsent(alias, () => []);
    final existingIndex = _compatibleAliasIndex(
      merged,
      existingIndexes,
      candidate,
    );
    if (existingIndex == null) {
      existingIndexes.add(merged.length);
      merged.add(candidate);
    } else {
      merged[existingIndex] = _preferCu(merged[existingIndex], candidate);
    }
  }

  final result = <SerialPortMetadata>[];
  final indexesById = <String, int>{};
  for (final candidate in merged) {
    final existingIndex = indexesById[candidate.canonicalId];
    if (existingIndex == null) {
      indexesById[candidate.canonicalId] = result.length;
      result.add(candidate);
    } else {
      final existing = result[existingIndex];
      if (_isBetterBengleInterface(existing, candidate)) {
        result[existingIndex] = candidate;
      }
    }
  }
  return result;
}

Set<String> trackedSerialIdentities({
  required Iterable<String> trackedIds,
  required Iterable<String> trackedPaths,
}) => {
  ...trackedIds,
  for (final path in trackedPaths) ...desktopSerialLegacyIds(path),
};

String _basename(String path) => path.split('/').last;

bool _isCuPath(String path) => _basename(path).startsWith('cu.');

int? _compatibleAliasIndex(
  List<SerialPortMetadata> candidates,
  List<int> indexes,
  SerialPortMetadata incoming,
) {
  for (final index in indexes) {
    final existing = candidates[index];
    if (serialCandidatesConflict(existing, incoming)) {
      _serialReconcileLog.warning(
        'Bengle alias interface conflict '
        '${existing.interfaceNumber} (${existing.path}) and '
        '${incoming.interfaceNumber} (${incoming.path}); retaining both',
      );
      continue;
    }
    return index;
  }
  return null;
}

bool serialCandidatesConflict(
  SerialPortMetadata first,
  SerialPortMetadata second,
) {
  if (!_sameSerialAlias(first.path, second.path)) return false;
  if (!_knownBengleInterface(first.interfaceNumber) ||
      !_knownBengleInterface(second.interfaceNumber) ||
      first.interfaceNumber == second.interfaceNumber) {
    return false;
  }
  return (first.productName == 'Bengle' && second.productName == 'Bengle') ||
      (first.productName == null && second.productName == 'Bengle') ||
      (first.productName == 'Bengle' && second.productName == null);
}

bool serialCandidateShouldSkipKnownAuxiliary(
  SerialPortMetadata candidate,
  Iterable<SerialPortMetadata> allCandidates,
) {
  if (candidate.productName != null ||
      !_knownBengleInterface(candidate.interfaceNumber) ||
      candidate.interfaceNumber == 0) {
    return false;
  }
  return allCandidates.any(
    (sibling) =>
        sibling.path != candidate.path &&
        sibling.productName == 'Bengle' &&
        serialCandidatesConflict(candidate, sibling),
  );
}

bool _knownBengleInterface(int? interfaceNumber) =>
    interfaceNumber != null && interfaceNumber >= 0;

bool _sameSerialAlias(String firstPath, String secondPath) {
  final first = _serialAliasPattern.firstMatch(_basename(firstPath));
  final second = _serialAliasPattern.firstMatch(_basename(secondPath));
  return first != null && second != null && first.group(1) == second.group(1);
}

bool serialCandidateShouldReplace(
  SerialPortMetadata existing,
  SerialPortMetadata incoming,
) {
  if (existing.canonicalId != incoming.canonicalId) return false;
  if (existing.productName != 'Bengle' || incoming.productName != 'Bengle') {
    return false;
  }
  return _bengleInterfaceRank(incoming.interfaceNumber) >
      _bengleInterfaceRank(existing.interfaceNumber);
}

SerialPortMetadata _preferCu(
  SerialPortMetadata existing,
  SerialPortMetadata incoming,
) {
  final preferred = _isCuPath(incoming.path) && !_isCuPath(existing.path)
      ? incoming
      : existing;
  final other = identical(preferred, existing) ? incoming : existing;
  return mergeCompatibleSerialMetadata(preferred, [other]);
}

SerialPortMetadata mergeCompatibleSerialMetadata(
  SerialPortMetadata candidate,
  Iterable<SerialPortMetadata> allCandidates, {
  bool allowUnrelatedProducts = true,
}) {
  var merged = candidate;
  for (final sibling in allCandidates) {
    if (sibling.path == candidate.path ||
        !_sameSerialAlias(candidate.path, sibling.path) ||
        serialCandidatesConflict(candidate, sibling) ||
        (!allowUnrelatedProducts &&
            (!_isBengleOrMissing(candidate.productName) ||
                !_isBengleOrMissing(sibling.productName)))) {
      continue;
    }
    merged = _mergeUsbMetadata(merged, sibling);
  }
  return merged;
}

SerialPortMetadata _mergeUsbMetadata(
  SerialPortMetadata preferred,
  SerialPortMetadata other,
) {
  final preferredHasUsb = preferred.vid != null && preferred.pid != null;
  final otherHasUsb = other.vid != null && other.pid != null;
  final usb = preferredHasUsb || !otherHasUsb ? preferred : other;
  final interfaceNumber = _mergeInterfaceNumber(preferred, other, usb);
  return SerialPortMetadata(
    path: preferred.path,
    name: preferred.name,
    transport: preferred.transport,
    productName: preferred.productName ?? other.productName,
    vid: usb.vid,
    pid: usb.pid,
    serial: usb.serial,
    interfaceNumber: interfaceNumber,
  );
}

int? _mergeInterfaceNumber(
  SerialPortMetadata preferred,
  SerialPortMetadata other,
  SerialPortMetadata usb,
) {
  if (preferred.productName != 'Bengle' && other.productName != 'Bengle') {
    return usb.interfaceNumber;
  }
  if (!_isBengleOrMissing(preferred.productName) ||
      !_isBengleOrMissing(other.productName)) {
    return usb.interfaceNumber;
  }
  return _bengleInterfaceRank(other.interfaceNumber) >
          _bengleInterfaceRank(preferred.interfaceNumber)
      ? other.interfaceNumber
      : preferred.interfaceNumber;
}

bool _isBengleOrMissing(String? productName) =>
    productName == null || productName == 'Bengle';

bool _isBetterBengleInterface(
  SerialPortMetadata preferred,
  SerialPortMetadata other,
) {
  if (preferred.productName != 'Bengle' || other.productName != 'Bengle') {
    return false;
  }
  return _bengleInterfaceRank(other.interfaceNumber) >
      _bengleInterfaceRank(preferred.interfaceNumber);
}

int _bengleInterfaceRank(int? interfaceNumber) {
  if (interfaceNumber == 0) return 3;
  if (interfaceNumber == null || interfaceNumber < 0) return 1;
  return 2;
}

class TrackedPortSnapshot {
  final String path;

  final bool isHdsSerial;

  final bool present;

  final ConnectionState state;

  const TrackedPortSnapshot({
    required this.path,
    required this.isHdsSerial,
    required this.present,
    required this.state,
  });
}

class SerialReconcilePlan {
  final bool livenessPass;

  final Set<String> release;

  final Set<String> reap;

  final Set<String> suppressAdd;

  final Set<String> suppressRemove;

  final Set<String> hdsForget;

  SerialReconcilePlan({
    required this.livenessPass,
    required this.release,
    required this.reap,
    required this.suppressAdd,
    required this.suppressRemove,
    required this.hdsForget,
  }) : assert(
         release.intersection(reap).isEmpty,
         'a released path must not also be reaped',
       ),
       assert(
         suppressAdd.intersection(suppressRemove).isEmpty,
         'suppressAdd and suppressRemove must be disjoint (add wins)',
       );
}

SerialReconcilePlan planSerialReconcile({
  required bool explicitScan,
  required int livenessTick,
  required int livenessEveryN,
  required List<TrackedPortSnapshot> tracked,
  required Set<String> hdsPaths,
}) {
  final livenessPass = explicitScan || (livenessTick % livenessEveryN == 0);

  final release = <String>{};
  if (livenessPass) {
    for (final t in tracked) {
      if (t.isHdsSerial &&
          t.state != ConnectionState.connected &&
          t.state != ConnectionState.connecting) {
        release.add(t.path);
      }
    }
  }

  final reap = <String>{};
  final suppressAdd = <String>{};
  final suppressRemove = <String>{};
  final hdsForget = <String>{};
  for (final t in tracked) {
    if (release.contains(t.path)) continue;
    final portGone = !t.present;
    final selfDisconnected = t.state == ConnectionState.disconnected;
    if (!portGone && !selfDisconnected) continue;
    reap.add(t.path);
    if (portGone) {
      suppressRemove.add(t.path);
      hdsForget.add(t.path);
    } else {
      suppressAdd.add(t.path);
    }
  }

  if (livenessPass) suppressRemove.addAll(hdsPaths);
  suppressRemove.removeAll(suppressAdd);

  return SerialReconcilePlan(
    livenessPass: livenessPass,
    release: release,
    reap: reap,
    suppressAdd: suppressAdd,
    suppressRemove: suppressRemove,
    hdsForget: hdsForget,
  );
}

Set<String> hdsResuppressionPaths({
  required Set<String> hdsPaths,
  required Set<String> presentPorts,
  required Set<String> trackedPaths,
}) => {
  for (final p in hdsPaths)
    if (presentPorts.contains(p) && !trackedPaths.contains(p)) p,
};

bool serialDevicesChanged(Set<String> currentIds, Set<String> lastEmittedIds) =>
    currentIds.length != lastEmittedIds.length ||
    !currentIds.containsAll(lastEmittedIds);

bool serialPortMatchesCandidate({
  required String name,
  required String transport,
  String? productName,
}) {
  if (transport == 'Bluetooth') return false;
  if (productName == 'DE1' ||
      productName == 'Bengle' ||
      productName == 'Half Decent Scale') {
    return true;
  }
  if (name.contains('serial') ||
      name.contains('usbmodem') ||
      name.contains('ttyACM') ||
      name.contains('ttyUSB')) {
    return true;
  }
  if (transport == 'USB' && name.startsWith('COM')) return true;
  return false;
}
