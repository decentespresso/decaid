import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/storage/app_directories.dart';

class ResetReport {
  final List<String> moved;
  final List<String> renameFailures;
  final List<String> leftovers;

  const ResetReport({
    this.moved = const [],
    this.renameFailures = const [],
    this.leftovers = const [],
  });

  bool get isClean => renameFailures.isEmpty && leftovers.isEmpty;
}

enum DatabaseOwnerResetStatus { reset, alreadyClean, incomplete, refused }

enum DatabaseOwnerResetFailure {
  rootTraversalComponent,
  rootMissing,
  rootIsLink,
  rootNotDirectory,
  rootUnlistable,
  invalidDatabaseFileName,
  nonAsciiEntryName,
  legacyQuarantinePresent,
  ownedPathIsLink,
  ownedPathIsDirectory,
  ownedPathNotRegularFile,
  ambiguousOwnedName,
  quarantineIsLink,
  quarantineNotDirectory,
  quarantineUnlistable,
  unexpectedQuarantineEntry,
  quarantineEntryNotRegularFile,
  quarantineCreateFailed,
  renameFailed,
  deleteFailed,
  absenceUnconfirmed,
}

class DatabaseOwnerResetReport {
  final DatabaseOwnerResetStatus status;
  final List<String> removedPaths;
  final List<String> reclaimedPaths;
  final List<DatabaseOwnerResetFailure> failures;

  const DatabaseOwnerResetReport({
    required this.status,
    this.removedPaths = const [],
    this.reclaimedPaths = const [],
    this.failures = const [],
  });

  bool get isClean =>
      status == DatabaseOwnerResetStatus.reset ||
      status == DatabaseOwnerResetStatus.alreadyClean;
}

class DatabaseReset {
  DatabaseReset({required this._driftFile, required this._hiveDir});

  static const String quarantineSuffix = '.reset-';

  final String _driftFile;
  final String? _hiveDir;

  static String ownedQuarantinePath(String root, String databaseFileName) =>
      p.join(root, '.$databaseFileName.owner-reset');

  static Future<DatabaseOwnerResetReport> resetOwnedDatabase({
    required String root,
    required String databaseFileName,
  }) async {
    DatabaseOwnerResetReport refused(DatabaseOwnerResetFailure failure) =>
        DatabaseOwnerResetReport(
          status: DatabaseOwnerResetStatus.refused,
          failures: List.unmodifiable([failure]),
        );

    if (!_isSupportedDatabaseFileName(databaseFileName)) {
      return refused(DatabaseOwnerResetFailure.invalidDatabaseFileName);
    }

    final boundary = validatedRootBoundary(root);
    if (boundary.failure != null) {
      return refused(boundary.failure!);
    }
    final rootSpelling = boundary.spelling!;

    final rootType = await FileSystemEntity.type(
      rootSpelling,
      followLinks: false,
    );
    if (rootType == FileSystemEntityType.notFound) {
      return refused(DatabaseOwnerResetFailure.rootMissing);
    }
    if (rootType == FileSystemEntityType.link) {
      return refused(DatabaseOwnerResetFailure.rootIsLink);
    }
    if (rootType != FileSystemEntityType.directory) {
      return refused(DatabaseOwnerResetFailure.rootNotDirectory);
    }

    final rootEntries = await _listDirectory(rootSpelling);
    if (rootEntries == null) {
      return refused(DatabaseOwnerResetFailure.rootUnlistable);
    }

    final ownedNames = <String>[
      databaseFileName,
      '$databaseFileName-wal',
      '$databaseFileName-shm',
      '$databaseFileName-journal',
    ];
    final quarantineName = p.basename(
      ownedQuarantinePath(rootSpelling, databaseFileName),
    );

    for (final entry in rootEntries) {
      final name = p.basename(entry.path);
      if (_hasNonAsciiName(name)) {
        return refused(DatabaseOwnerResetFailure.nonAsciiEntryName);
      }
      if (_isLegacyQuarantineName(name, ownedNames)) {
        return refused(DatabaseOwnerResetFailure.legacyQuarantinePresent);
      }
    }

    final liveFiles = <String, File>{};
    for (final name in ownedNames) {
      final observed = _classifyEntry(rootEntries, name);
      if (observed.failure != null) return refused(observed.failure!);
      if (observed.file != null) liveFiles[name] = observed.file!;
    }

    if (_hasCaseFoldCollision(rootEntries, quarantineName)) {
      return refused(DatabaseOwnerResetFailure.ambiguousOwnedName);
    }
    final quarantineEntry = _entryNamed(rootEntries, quarantineName);
    final reclaimable = <String>[];
    if (quarantineEntry != null) {
      if (quarantineEntry is Link) {
        return refused(DatabaseOwnerResetFailure.quarantineIsLink);
      }
      if (quarantineEntry is! Directory) {
        return refused(DatabaseOwnerResetFailure.quarantineNotDirectory);
      }
      final entries = await _listDirectory(quarantineEntry.path);
      if (entries == null) {
        return refused(DatabaseOwnerResetFailure.quarantineUnlistable);
      }
      for (final entry in entries) {
        final name = p.basename(entry.path);
        if (_hasNonAsciiName(name)) {
          return refused(DatabaseOwnerResetFailure.nonAsciiEntryName);
        }
        if (!ownedNames.contains(name)) {
          return refused(DatabaseOwnerResetFailure.unexpectedQuarantineEntry);
        }
        if (entry is! File ||
            entry.statSync().type != FileSystemEntityType.file) {
          return refused(
            DatabaseOwnerResetFailure.quarantineEntryNotRegularFile,
          );
        }
        reclaimable.add(entry.path);
      }
    }

    final failures = <DatabaseOwnerResetFailure>[];
    final reclaimedPaths = <String>[];
    for (final path in reclaimable) {
      if (await _deleteFile(path)) {
        reclaimedPaths.add(path);
      } else if (!failures.contains(DatabaseOwnerResetFailure.deleteFailed)) {
        failures.add(DatabaseOwnerResetFailure.deleteFailed);
      }
    }

    DatabaseOwnerResetReport incomplete() => DatabaseOwnerResetReport(
      status: DatabaseOwnerResetStatus.incomplete,
      reclaimedPaths: List.unmodifiable(reclaimedPaths.toList()),
      failures: List.unmodifiable(failures.toList()),
    );

    if (failures.isNotEmpty) return incomplete();

    if (quarantineEntry != null &&
        !await _deleteEmptyDirectory(quarantineEntry.path)) {
      failures.add(DatabaseOwnerResetFailure.deleteFailed);
      return incomplete();
    }

    if (liveFiles.isEmpty) {
      return DatabaseOwnerResetReport(
        status: DatabaseOwnerResetStatus.alreadyClean,
        reclaimedPaths: List.unmodifiable(reclaimedPaths),
      );
    }

    final quarantineRoot = Directory(
      ownedQuarantinePath(rootSpelling, databaseFileName),
    );
    try {
      await quarantineRoot.create();
    } catch (_) {
      failures.add(DatabaseOwnerResetFailure.quarantineCreateFailed);
      return incomplete();
    }

    final removedPaths = <String>[];
    for (final name in ownedNames) {
      final source = liveFiles[name];
      if (source == null) continue;
      final destination = p.join(quarantineRoot.path, name);
      try {
        await source.rename(destination);
      } catch (_) {
        failures.add(DatabaseOwnerResetFailure.renameFailed);
        if (name == databaseFileName) break;
        continue;
      }
      if (await _deleteFile(destination)) {
        removedPaths.add(source.path);
      } else {
        failures.add(DatabaseOwnerResetFailure.deleteFailed);
      }
    }

    if (failures.isEmpty && !await _deleteEmptyDirectory(quarantineRoot.path)) {
      failures.add(DatabaseOwnerResetFailure.deleteFailed);
    }

    if (failures.isEmpty) {
      final verification = await _listDirectory(rootSpelling);
      if (verification == null) {
        failures.add(DatabaseOwnerResetFailure.absenceUnconfirmed);
      } else {
        for (final name in [...ownedNames, quarantineName]) {
          if (_hasEquivalentName(verification, name)) {
            failures.add(DatabaseOwnerResetFailure.absenceUnconfirmed);
            break;
          }
        }
      }
    }

    return DatabaseOwnerResetReport(
      status: failures.isEmpty
          ? DatabaseOwnerResetStatus.reset
          : DatabaseOwnerResetStatus.incomplete,
      removedPaths: List.unmodifiable(removedPaths.toList()),
      reclaimedPaths: List.unmodifiable(reclaimedPaths.toList()),
      failures: List.unmodifiable(failures.toList()),
    );
  }

  static const String _parentComponent = '..';
  static const int _slash = 0x2f;
  static const int _backslash = 0x5c;
  static const int _dot = 0x2e;
  static const int _colon = 0x3a;
  static const int _question = 0x3f;
  static final RegExp _windowsSeparators = RegExp(r'[\\/]');
  static final RegExp _posixSeparators = RegExp('/');
  static final RegExp _driveParentComponent = RegExp(r'^[A-Za-z]:\.\.$');

  @visibleForTesting
  static ({String? spelling, DatabaseOwnerResetFailure? failure})
  validatedRootBoundary(String root, {p.Style? style}) {
    final windows = (style ?? p.style) == p.Style.windows;
    for (final part in root.split(
      windows ? _windowsSeparators : _posixSeparators,
    )) {
      if (part == _parentComponent ||
          (windows && _driveParentComponent.hasMatch(part))) {
        return (
          spelling: null,
          failure: DatabaseOwnerResetFailure.rootTraversalComponent,
        );
      }
    }

    final floor = _rootFloorLength(root, windows: windows);
    var end = root.length;
    while (end > floor) {
      if (_isSeparator(root.codeUnitAt(end - 1), windows)) {
        end -= 1;
        continue;
      }
      final dotIndex = end - 1;
      if (root.codeUnitAt(dotIndex) != _dot) break;
      final atFloor = dotIndex == floor;
      if (!atFloor && !_isSeparator(root.codeUnitAt(dotIndex - 1), windows)) {
        break;
      }
      final next = atFloor || dotIndex - 1 == floor ? floor : dotIndex - 1;
      if (next == 0) break;
      end = next;
    }

    return (spelling: root.substring(0, end), failure: null);
  }

  static int _rootFloorLength(String raw, {required bool windows}) {
    if (!windows) {
      var index = 0;
      while (index < raw.length && raw.codeUnitAt(index) == _slash) {
        index += 1;
      }
      return index;
    }

    var index = 0;
    while (index < raw.length && _isSeparator(raw.codeUnitAt(index), windows)) {
      index += 1;
    }
    if (index == 1) return 1;
    if (index < 2) {
      if (raw.length < 2 ||
          !_isAsciiLetter(raw.codeUnitAt(0)) ||
          raw.codeUnitAt(1) != _colon) {
        return 0;
      }
      if (raw.length > 2 && _isSeparator(raw.codeUnitAt(2), windows)) return 3;
      return 2;
    }

    var cursor = index;
    if (raw.length > cursor + 1 &&
        (raw.codeUnitAt(cursor) == _question ||
            raw.codeUnitAt(cursor) == _dot) &&
        _isSeparator(raw.codeUnitAt(cursor + 1), windows)) {
      cursor += 2;
      if (raw.length >= cursor + 4 &&
          _asciiLower(raw.substring(cursor, cursor + 3)) == 'unc' &&
          _isSeparator(raw.codeUnitAt(cursor + 3), windows)) {
        cursor += 4;
      }
    }
    final driveEnd = cursor + 3;
    if (raw.length >= driveEnd &&
        _isAsciiLetter(raw.codeUnitAt(cursor)) &&
        raw.codeUnitAt(cursor + 1) == _colon &&
        _isSeparator(raw.codeUnitAt(cursor + 2), windows)) {
      return driveEnd;
    }
    final serverEnd = _componentEnd(raw, cursor);
    if (serverEnd >= raw.length) return cursor;
    return _componentEnd(raw, serverEnd + 1);
  }

  static int _componentEnd(String raw, int start) {
    var index = start;
    while (index < raw.length && !_isSeparator(raw.codeUnitAt(index), true)) {
      index += 1;
    }
    return index;
  }

  static bool _isSeparator(int unit, bool windows) =>
      unit == _slash || (windows && unit == _backslash);

  static bool _isAsciiLetter(int unit) =>
      (unit >= 0x41 && unit <= 0x5a) || (unit >= 0x61 && unit <= 0x7a);

  static final RegExp _databaseFileNameShape = RegExp(
    r'^[A-Za-z0-9_-][A-Za-z0-9._-]*$',
  );

  static const Set<String> _reservedDeviceNames = {
    'con',
    'prn',
    'aux',
    'nul',
    'com1',
    'com2',
    'com3',
    'com4',
    'com5',
    'com6',
    'com7',
    'com8',
    'com9',
    'lpt1',
    'lpt2',
    'lpt3',
    'lpt4',
    'lpt5',
    'lpt6',
    'lpt7',
    'lpt8',
    'lpt9',
  };

  static bool _isSupportedDatabaseFileName(String name) {
    if (!_databaseFileNameShape.hasMatch(name)) return false;
    if (name.endsWith('.')) return false;
    return !_reservedDeviceNames.contains(_asciiLower(name.split('.').first));
  }

  static bool _hasNonAsciiName(String name) =>
      name.codeUnits.any((unit) => unit > 0x7f);

  static bool _isLegacyQuarantineName(String name, List<String> ownedNames) {
    final folded = _asciiLower(name);
    return ownedNames.any(
      (owned) => folded.startsWith('${_asciiLower(owned)}$quarantineSuffix'),
    );
  }

  static bool _hasEquivalentName(List<FileSystemEntity> entries, String name) {
    final folded = _asciiLower(name);
    return entries.any((entry) {
      final other = p.basename(entry.path);
      if (_hasNonAsciiName(other)) return true;
      return _asciiLower(other) == folded;
    });
  }

  static FileSystemEntity? _entryNamed(
    List<FileSystemEntity> entries,
    String name,
  ) {
    for (final entry in entries) {
      if (p.basename(entry.path) == name) return entry;
    }
    return null;
  }

  static bool _hasCaseFoldCollision(
    List<FileSystemEntity> entries,
    String name,
  ) {
    final folded = _asciiLower(name);
    return entries.any((entry) {
      final other = p.basename(entry.path);
      return other != name && _asciiLower(other) == folded;
    });
  }

  static String _asciiLower(String value) {
    final buffer = StringBuffer();
    for (final unit in value.codeUnits) {
      buffer.writeCharCode(unit >= 0x41 && unit <= 0x5a ? unit + 0x20 : unit);
    }
    return buffer.toString();
  }

  static ({File? file, DatabaseOwnerResetFailure? failure}) _classifyEntry(
    List<FileSystemEntity> entries,
    String name,
  ) {
    if (_hasCaseFoldCollision(entries, name)) {
      return (
        file: null,
        failure: DatabaseOwnerResetFailure.ambiguousOwnedName,
      );
    }
    final entry = _entryNamed(entries, name);
    if (entry == null) return (file: null, failure: null);
    if (entry is Link) {
      return (file: null, failure: DatabaseOwnerResetFailure.ownedPathIsLink);
    }
    if (entry is Directory) {
      return (
        file: null,
        failure: DatabaseOwnerResetFailure.ownedPathIsDirectory,
      );
    }
    if (entry is! File || entry.statSync().type != FileSystemEntityType.file) {
      return (
        file: null,
        failure: DatabaseOwnerResetFailure.ownedPathNotRegularFile,
      );
    }
    return (file: entry, failure: null);
  }

  static Future<List<FileSystemEntity>?> _listDirectory(String path) async {
    try {
      return await Directory(path).list(followLinks: false).toList();
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _deleteFile(String path) async {
    try {
      await File(path).delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _deleteEmptyDirectory(String path) async {
    try {
      await Directory(path).delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<DatabaseReset> fromAppDirectories() async {
    return DatabaseReset(
      driftFile: await AppDirectories.driftFile,
      hiveDir: await AppDirectories.hive,
    );
  }

  Future<ResetReport> run() async {
    final targets = <String>[
      _driftFile,
      '$_driftFile-wal',
      '$_driftFile-shm',
      '$_driftFile-journal',
    ];
    final hiveDir = _hiveDir;
    if (hiveDir != null) targets.add(hiveDir);
    final timestamp = DateTime.now().toUtc().toIso8601String().replaceAll(
      ':',
      '-',
    );
    final moved = <String>[];
    final renameFailures = <String>[];
    final leftovers = <String>[];
    final renamed = <({String original, String reset})>[];

    for (final target in targets) {
      await _reclaimQuarantine(target, leftovers);
      final entity = FileSystemEntity.typeSync(target, followLinks: false);
      if (entity == FileSystemEntityType.notFound) continue;
      final resetPath = '$target$quarantineSuffix$timestamp';
      try {
        if (entity == FileSystemEntityType.directory) {
          await Directory(target).rename(resetPath);
        } else {
          await File(target).rename(resetPath);
        }
        renamed.add((original: target, reset: resetPath));
      } catch (_) {
        renameFailures.add(target);
      }
    }

    for (final item in renamed) {
      if (await _deletePath(item.reset)) {
        moved.add(item.original);
      } else {
        leftovers.add(item.reset);
      }
    }

    return ResetReport(
      moved: List.unmodifiable(moved),
      renameFailures: List.unmodifiable(renameFailures),
      leftovers: List.unmodifiable(leftovers),
    );
  }

  Future<void> _reclaimQuarantine(String target, List<String> leftovers) async {
    final directory = Directory(p.dirname(target));
    if (!await directory.exists()) return;
    final prefix = '${p.basename(target)}$quarantineSuffix';
    await for (final entry in directory.list(followLinks: false)) {
      if (!p.basename(entry.path).startsWith(prefix)) continue;
      if (!await _deletePath(entry.path)) leftovers.add(entry.path);
    }
  }

  Future<bool> _deletePath(String path) async {
    try {
      if (FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.directory) {
        await Directory(path).delete(recursive: true);
      } else {
        await File(path).delete();
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
