import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/storage/new_owner_recovery_admission.dart';
import 'package:reaprime/src/services/storage/new_owner_reset_journal.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const String _manifestAssetKey = 'assets/bundled_skins/manifest.json';
const String _skinId = 'studio.skin';
const String _sourceId = 'vendor-bundle';
const String _assetKey = 'assets/bundled_skins/vendor-bundle.zip';
const String _otherSourceId = 'other-bundle';
const String _otherAssetKey = 'assets/bundled_skins/other-bundle.zip';

class _MapAssetBundle extends AssetBundle {
  _MapAssetBundle(this.assets);

  final Map<String, Uint8List> assets;
  final List<String> loads = [];

  @override
  Future<ByteData> load(String key) async {
    loads.add(key);
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Unable to load asset: "$key".');
    }
    return ByteData.sublistView(bytes);
  }
}

Uint8List _utf8Bytes(Object value) =>
    Uint8List.fromList(utf8.encode(jsonEncode(value)));

String _sourceAssetKey(String sourceId) => 'assets/bundled_skins/$sourceId.zip';

Uint8List _skinZip({
  required String id,
  String root = '',
  Map<String, String> files = const {},
}) {
  final archive = Archive();
  if (root.isNotEmpty) {
    archive.addFile(ArchiveFile.directory('$root/'));
  }
  String named(String name) => root.isEmpty ? name : '$root/$name';
  archive.addFile(
    ArchiveFile.string(named('skin-manifest.json'), jsonEncode({'id': id})),
  );
  archive.addFile(ArchiveFile.string(named('index.html'), '<html>skin</html>'));
  files.forEach((name, content) {
    archive.addFile(ArchiveFile.string(named(name), content));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

final class _FaultOperations
    implements
        NewOwnerResetJournalFileOperations,
        NewOwnerResetJournalBoundedFileRead,
        NewOwnerResetJournalDirectoryObservation {
  static const NewOwnerResetJournalFileOperations _inner =
      IoNewOwnerResetJournalFileOperations();

  final Set<String> failBytesPaths = {};
  final Set<String> failFlushPaths = {};
  final Set<String> failClosePaths = {};
  final Set<String> failOpenPaths = {};
  final Set<String> failRenameTargets = {};
  final Set<String> renameCommitsThenFailsTargets = {};
  final Set<String> renameCopiesThenFailsTargets = {};
  final Set<String> renameLeavesStagingTargets = {};
  final Map<String, void Function()> renameHooks = {};
  final Set<String> corruptReadPaths = {};
  final Set<String> notFoundTypePaths = {};
  int? failListingsFromCall;

  final List<String> stagedOpens = [];
  final List<String> renames = [];
  final List<String> deleted = [];
  final List<String> readPaths = [];
  final List<String> events = [];
  final List<int> readBounds = [];
  final List<int> writtenLengths = [];
  int flushCalls = 0;
  int closeCalls = 0;

  @override
  FileSystemEntityType typeSync(String path) {
    if (notFoundTypePaths.contains(path)) return FileSystemEntityType.notFound;
    return _inner.typeSync(path);
  }

  @override
  List<String> listEntryNamesSync(String path) {
    final threshold = failListingsFromCall;
    if (threshold != null && readPaths.length >= threshold) {
      throw FileSystemException('injected root listing failure', path);
    }
    return (_inner as NewOwnerResetJournalDirectoryObservation)
        .listEntryNamesSync(path);
  }

  @override
  List<int> readBytesSync(String path) => _inner.readBytesSync(path);

  @override
  int lengthSync(String path) => _inner.lengthSync(path);

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) {
    readPaths.add(path);
    events.add('read:$path');
    readBounds.add(maxBytes);
    final bytes = (_inner as NewOwnerResetJournalBoundedFileRead)
        .readBytesBoundedSync(path, maxBytes: maxBytes);
    if (corruptReadPaths.contains(path) && bytes.isNotEmpty) {
      bytes[bytes.length - 1] ^= 0xff;
    }
    return bytes;
  }

  @override
  NewOwnerResetJournalStagedWrite openStaged(String path) {
    if (failOpenPaths.contains(path)) {
      throw const FileSystemException('injected open failure');
    }
    stagedOpens.add(path);
    events.add('stage:$path');
    return _FaultStagedWrite(this, path, _inner.openStaged(path));
  }

  @override
  void renameSync(String from, String to) {
    renames.add(to);
    events.add('rename:$to');
    if (renameCommitsThenFailsTargets.contains(to)) {
      _inner.renameSync(from, to);
      throw const FileSystemException('injected rename failure after commit');
    }
    if (renameCopiesThenFailsTargets.contains(to)) {
      File(to).writeAsBytesSync(File(from).readAsBytesSync());
      throw const FileSystemException('injected rename copy failure');
    }
    if (renameLeavesStagingTargets.contains(to)) {
      File(to).writeAsBytesSync(File(from).readAsBytesSync());
      return;
    }
    if (failRenameTargets.contains(to)) {
      throw const FileSystemException('injected rename failure');
    }
    _inner.renameSync(from, to);
    renameHooks[to]?.call();
  }

  @override
  void deleteSync(String path) {
    deleted.add(path);
    _inner.deleteSync(path);
  }
}

final class _FaultStagedWrite implements NewOwnerResetJournalStagedWrite {
  _FaultStagedWrite(this._owner, this._path, this._inner);

  final _FaultOperations _owner;
  final String _path;
  final NewOwnerResetJournalStagedWrite _inner;

  @override
  void writeBytes(List<int> bytes) {
    if (_owner.failBytesPaths.contains(_path)) {
      throw const FileSystemException('injected byte-write failure');
    }
    _owner.writtenLengths.add(bytes.length);
    _inner.writeBytes(bytes);
  }

  @override
  void flush() {
    _owner.flushCalls++;
    if (_owner.failFlushPaths.contains(_path)) {
      throw const FileSystemException('injected flush failure');
    }
    _inner.flush();
  }

  @override
  void close() {
    _owner.closeCalls++;
    _inner.close();
    if (_owner.failClosePaths.contains(_path)) {
      throw const FileSystemException('injected close failure');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory workspace;
  late Directory recoveryRoot;
  late Directory webUiDir;
  late SettingsController settings;
  late String liveRootCanary;

  String journalPath() =>
      p.join(recoveryRoot.path, newOwnerResetJournalFileName);

  String journalStagingPath() => '${journalPath()}.tmp';

  String slotPath() =>
      p.join(recoveryRoot.path, newOwnerRetainedSkinPackageFileName);

  String stagingPath() =>
      p.join(recoveryRoot.path, newOwnerRetainedSkinPackageStagingFileName);

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.resetStatic();

    workspace = Directory.systemTemp.createTempSync('retained-recovery');
    recoveryRoot = Directory(p.join(workspace.path, 'recovery'))..createSync();
    webUiDir = Directory(p.join(workspace.path, 'web-ui'))..createSync();
    liveRootCanary = 'sqlite-canary';
    File(p.join(workspace.path, 'streamline_bridge.sqlite'))
        .writeAsStringSync(liveRootCanary);

    settings = SettingsController(SharedPreferencesSettingsService());

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => workspace.path,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    SharedPreferencesAsyncPlatform.instance = null;
    SharedPreferences.resetStatic();
    if (workspace.existsSync()) workspace.deleteSync(recursive: true);
  });

  WebUIStorage newStorage({AssetBundle? assets}) {
    final storage = WebUIStorage(
      settings,
      webUIDir: webUiDir,
      bundledSkinAssets: assets,
    );
    storage.debugInitWithWebUIDir(webUiDir);
    return storage;
  }

  Future<CleanSkinSourceAcquisition> acquire(
    Uint8List zip, {
    String skinId = _skinId,
    String assetKey = _assetKey,
  }) async {
    final storage = newStorage(
      assets: _MapAssetBundle({
        _manifestAssetKey: _utf8Bytes(const [_sourceId, _otherSourceId]),
        _sourceAssetKey(_sourceId): zip,
        _sourceAssetKey(_otherSourceId): zip,
      }),
    );
    final acquisition = await storage.acquireCleanBundledSkinSource(
      skinId: skinId,
      bundledAssetKey: assetKey,
    );
    expect(acquisition.status, CleanSkinSourceAcquisitionStatus.acquired);
    return acquisition;
  }

  NewOwnerResetRetainedConfiguration retainedSelection({
    String skinId = _skinId,
    String assetKey = _assetKey,
  }) => NewOwnerResetRetainedConfiguration.fromJson({
    'preferredMachineId': 'synthetic-machine-a',
    'preferredScaleId': 'usb-hds:any',
    'skin': {'skinId': skinId, 'packageId': assetKey},
    'machineMetadata': {'implementation': 'unifiedDe1', 'transportType': 'ble'},
    'scaleMetadata': null,
  }, schemaVersion: newOwnerResetJournalSchemaVersion);

  NewOwnerResetJournalFileStore freshStore() =>
      NewOwnerResetJournalFileStore(File(journalPath()));

  NewOwnerPreparedRetentionSnapshot prepare(
    CleanSkinSourceAcquisition acquisition, {
    NewOwnerResetRetainedConfiguration? retained,
    _FaultOperations? operations,
  }) =>
      NewOwnerResetJournalFileStore(
        File(journalPath()),
        operations: operations ?? const IoNewOwnerResetJournalFileOperations(),
      ).prepareRetainedRecovery(
        recoveryRoot: recoveryRoot,
        retained: retained ?? retainedSelection(),
        acquisition: acquisition,
      );

  NewOwnerPreparedRetentionReadResult readFromRootOnly({
    _FaultOperations? operations,
    Directory? root,
  }) => NewOwnerResetJournalFileStore(
    File(p.join((root ?? recoveryRoot).path, newOwnerResetJournalFileName)),
    operations: operations ?? const IoNewOwnerResetJournalFileOperations(),
  ).readPreparedRetainedRecovery(recoveryRoot: root ?? recoveryRoot);

  Map<String, Object?> envelopeJson(
    Uint8List zip, {
    String skinId = _skinId,
    String assetKey = _assetKey,
  }) => {
    'schemaVersion': newOwnerRetainedPreparedSchemaVersion,
    'state': newOwnerRetainedPreparedStateName,
    'retained': retainedSelection(skinId: skinId, assetKey: assetKey).toJson(),
    'package': {
      'skinId': skinId,
      'bundledAssetKey': assetKey,
      'byteLength': zip.length,
      'sha256Hex': sha256.convert(zip).toString(),
    },
  };

  void writeJournalJson(Object? json) =>
      File(journalPath()).writeAsStringSync(jsonEncode(json));

  void writeSlot(Uint8List zip) => File(slotPath()).writeAsBytesSync(zip);

  Map<String, dynamic> journalJson() =>
      jsonDecode(File(journalPath()).readAsStringSync())
          as Map<String, dynamic>;

  List<String> recoveryRootNames() =>
      recoveryRoot.listSync().map((entity) => p.basename(entity.path)).toList()
        ..sort();

  NewOwnerPreparedRetentionRejection? reasonOf(Object? result) =>
      switch (result) {
        NewOwnerPreparedRetentionRejected(:final reason) => reason,
        _ => null,
      };

  NewOwnerRetainedSkinPackageRejection? packageReasonOf(Object? result) =>
      switch (result) {
        NewOwnerPreparedRetentionRejected(:final packageRejection) =>
          packageRejection,
        _ => null,
      };

  Matcher throwsPrepared(NewOwnerPreparedRetentionRejection reason) => throwsA(
    isA<NewOwnerPreparedRetentionException>().having(
      (error) => error.reason,
      'reason',
      reason,
    ),
  );

  void expectCanariesIntact() {
    expect(
      File(p.join(workspace.path, 'streamline_bridge.sqlite'))
          .readAsStringSync(),
      liveRootCanary,
      reason: 'the unrelated live-root canary changed',
    );
  }

  void expectNoDeletions(_FaultOperations operations) =>
      expect(operations.deleted, isEmpty, reason: 'a path was deleted');

  group('recorded acquisition evidence', () {
    test('persists the exact prepared envelope only after the package is '
        'verified', () async {
      final zip = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'console.log("skin");'},
      );
      final acquisition = await acquire(zip);
      final retained = retainedSelection();

      final snapshot = prepare(acquisition);

      expect(snapshot.published, isTrue);
      expect(snapshot.retained.toJson(), retained.toJson());
      expect(snapshot.package.skinId, _skinId);
      expect(snapshot.package.bundledAssetKey, _assetKey);
      expect(snapshot.package.byteLength, zip.length);
      expect(snapshot.package.sha256Hex, sha256.convert(zip).toString());
      expect(journalJson(), envelopeJson(zip));
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(File(stagingPath()).existsSync(), isFalse);
      expect(File(journalStagingPath()).existsSync(), isFalse);
      expect(
        recoveryRootNames(),
        [newOwnerResetJournalFileName, newOwnerRetainedSkinPackageFileName]
          ..sort(),
      );
      expectCanariesIntact();
    });

    test('publishes the package before the envelope and never derives the '
        'expectations from later slot contents', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _FaultOperations();

      prepare(acquisition, operations: operations);

      expect(operations.renames, [slotPath(), journalPath()]);
      final slotRename = operations.events.indexOf('rename:${slotPath()}');
      final slotReadback = operations.events.indexOf(
        'read:${slotPath()}',
        slotRename + 1,
      );
      final markerRename = operations.events.indexOf('rename:${journalPath()}');
      expect(slotRename, greaterThanOrEqualTo(0));
      expect(
        slotReadback,
        greaterThan(slotRename),
        reason: 'the published package was not verified before the marker',
      );
      expect(
        markerRename,
        greaterThan(slotReadback),
        reason: 'the marker was published before the package readback',
      );
      final payloadLength = File(journalPath()).lengthSync();
      expect(operations.writtenLengths, [zip.length, payloadLength]);
      expect(operations.deleted, isEmpty);
    });

    test('refuses a slot that holds different bytes because the expectations '
        'come from the acquired source', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final conflicting = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'different'},
      );
      writeSlot(conflicting);
      final operations = _FaultOperations();

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(NewOwnerPreparedRetentionRejection.packageRejected),
      );
      expect(File(slotPath()).readAsBytesSync(), conflicting);
      expect(File(journalPath()).existsSync(), isFalse);
      expect(operations.stagedOpens, isEmpty);
      expectNoDeletions(operations);
    });

    test('refuses a selection that does not match the acquired source identity '
        'before any write', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _FaultOperations();
      final mismatchedSkin = retainedSelection(skinId: 'other.skin');
      final mismatchedPackage = retainedSelection(assetKey: _otherAssetKey);

      for (final retained in [mismatchedSkin, mismatchedPackage]) {
        expect(
          () =>
              prepare(acquisition, retained: retained, operations: operations),
          throwsPrepared(NewOwnerPreparedRetentionRejection.invalidSelection),
        );
      }
      expect(recoveryRoot.listSync(), isEmpty);
      expect(operations.stagedOpens, isEmpty);
      expectCanariesIntact();
    });

    test('refuses an incomplete retained selection and a source that was not '
        'acquired', () async {
      final zip = _skinZip(id: _skinId);
      final legacy = NewOwnerResetRetainedConfiguration.fromJson(const {
        'preferredMachineId': null,
        'preferredScaleId': 'usb-hds:any',
        'skin': null,
      }, schemaVersion: newOwnerResetJournalLegacySchemaVersion);
      expect(legacy.isComplete, isFalse);
      final storage = newStorage(
        assets: _MapAssetBundle({
          _manifestAssetKey: _utf8Bytes(const [_sourceId]),
        }),
      );
      final rejected = await storage.acquireCleanBundledSkinSource(
        skinId: _skinId,
        bundledAssetKey: _assetKey,
      );
      expect(rejected.isAcquired, isFalse);
      final acquired = await acquire(zip);

      expect(
        () => prepare(acquired, retained: legacy),
        throwsPrepared(NewOwnerPreparedRetentionRejection.invalidSelection),
      );
      expect(
        () => prepare(rejected),
        throwsPrepared(NewOwnerPreparedRetentionRejection.invalidSelection),
      );
      expect(recoveryRoot.listSync(), isEmpty);
    });
  });

  group('fixed journal slot binding', () {
    test('refuses a store file that is not the fixed slot inside the owned '
        'root before any read or write', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final outsideRoot = Directory(p.join(workspace.path, 'outside'))
        ..createSync();
      final otherRoot = Directory(p.join(workspace.path, 'other-recovery'))
        ..createSync();
      final operations = _FaultOperations();
      final cases = <String, File>{
        'outside the owned root': File(
          p.join(outsideRoot.path, newOwnerResetJournalFileName),
        ),
        'a different owned root': File(
          p.join(otherRoot.path, newOwnerResetJournalFileName),
        ),
        'a sibling name inside the owned root': File(
          p.join(recoveryRoot.path, 'new-owner-reset-journal-copy.json'),
        ),
      };

      for (final entry in cases.entries) {
        final store = NewOwnerResetJournalFileStore(
          entry.value,
          operations: operations,
        );
        expect(
          () => store.prepareRetainedRecovery(
            recoveryRoot: recoveryRoot,
            retained: retainedSelection(),
            acquisition: acquisition,
          ),
          throwsPrepared(
            NewOwnerPreparedRetentionRejection.journalSlotMismatch,
          ),
          reason: entry.key,
        );
        expect(
          reasonOf(
            store.readPreparedRetainedRecovery(recoveryRoot: recoveryRoot),
          ),
          NewOwnerPreparedRetentionRejection.journalSlotMismatch,
          reason: entry.key,
        );
        expect(entry.value.existsSync(), isFalse, reason: entry.key);
      }
      expect(recoveryRoot.listSync(), isEmpty);
      expect(outsideRoot.listSync(), isEmpty);
      expect(otherRoot.listSync(), isEmpty);
      expect(operations.readPaths, isEmpty);
      expect(operations.stagedOpens, isEmpty);
      expect(operations.deleted, isEmpty);
      expectCanariesIntact();
    });

    test('refuses the fixed slot addressed through a raw parent segment '
        'without writing', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final indirect = p.join(
        recoveryRoot.path,
        '..',
        p.basename(recoveryRoot.path),
        newOwnerResetJournalFileName,
      );
      final store = NewOwnerResetJournalFileStore(File(indirect));

      expect(
        () => store.prepareRetainedRecovery(
          recoveryRoot: recoveryRoot,
          retained: retainedSelection(),
          acquisition: acquisition,
        ),
        throwsPrepared(NewOwnerPreparedRetentionRejection.journalSlotMismatch),
      );
      expect(
        reasonOf(
          store.readPreparedRetainedRecovery(recoveryRoot: recoveryRoot),
        ),
        NewOwnerPreparedRetentionRejection.journalSlotMismatch,
      );
      expect(File(indirect).existsSync(), isFalse);
      expect(recoveryRoot.listSync(), isEmpty);
      expectCanariesIntact();
    });

    test('accepts the fixed slot addressed through a redundant dot '
        'segment', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final indirect = p.join(
        recoveryRoot.path,
        '.',
        newOwnerResetJournalFileName,
      );

      final snapshot = NewOwnerResetJournalFileStore(File(indirect))
          .prepareRetainedRecovery(
            recoveryRoot: recoveryRoot,
            retained: retainedSelection(),
            acquisition: acquisition,
          );

      expect(snapshot.published, isTrue);
      expect(journalJson(), envelopeJson(zip));
    });
  });

  group('owned root boundary', () {
    NewOwnerResetJournalFileStore storeFor(String spelling) =>
        NewOwnerResetJournalFileStore(
          File(p.join(spelling, newOwnerResetJournalFileName)),
        );

    test('refuses separator and terminal dot spellings of a linked owned root '
        'for both prepared entrypoints', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final link = Link(p.join(workspace.path, 'linked-owned-spellings'))
        ..createSync(recoveryRoot.path);
      final targetCanary = File(p.join(recoveryRoot.path, 'target-canary.txt'))
        ..writeAsStringSync('target');

      expect(prepare(acquisition).published, isTrue);
      final envelopeBytes = File(journalPath()).readAsBytesSync();
      final slotBytes = File(slotPath()).readAsBytesSync();
      final targetCanaryBytes = targetCanary.readAsBytesSync();
      final names = recoveryRootNames();

      for (final spelling in [
        link.path,
        '${link.path}/',
        '${link.path}/.',
        '${link.path}/./',
        '${link.path}//',
        '${link.path}/./.',
      ]) {
        expect(
          () => storeFor(spelling).prepareRetainedRecovery(
            recoveryRoot: Directory(spelling),
            retained: retainedSelection(),
            acquisition: acquisition,
          ),
          throwsPrepared(
            NewOwnerPreparedRetentionRejection.recoveryRootUnavailable,
          ),
          reason: spelling,
        );
        expect(
          reasonOf(
            storeFor(
              spelling,
            ).readPreparedRetainedRecovery(recoveryRoot: Directory(spelling)),
          ),
          NewOwnerPreparedRetentionRejection.recoveryRootUnavailable,
          reason: spelling,
        );
      }

      expect(File(journalPath()).readAsBytesSync(), envelopeBytes);
      expect(File(slotPath()).readAsBytesSync(), slotBytes);
      expect(targetCanary.readAsBytesSync(), targetCanaryBytes);
      expect(recoveryRootNames(), names);
      expectCanariesIntact();
    }, skip: Platform.isWindows ? 'symlinks need privileges on Windows' : null);

    test('refuses raw parent components in an owned root spelling without '
        'touching either directory', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final link = Link(p.join(workspace.path, 'linked-owned-parent'))
        ..createSync(recoveryRoot.path);
      final targetCanary = File(p.join(recoveryRoot.path, 'target-canary.txt'))
        ..writeAsStringSync('target');

      expect(prepare(acquisition).published, isTrue);
      final envelopeBytes = File(journalPath()).readAsBytesSync();
      final slotBytes = File(slotPath()).readAsBytesSync();
      final targetCanaryBytes = targetCanary.readAsBytesSync();
      final names = recoveryRootNames();

      for (final spelling in [
        p.join(recoveryRoot.path, '..', p.basename(recoveryRoot.path)),
        p.join(link.path, '..', p.basename(recoveryRoot.path)),
        p.join(recoveryRoot.path, '.', '..', p.basename(recoveryRoot.path)),
      ]) {
        expect(
          () => storeFor(spelling).prepareRetainedRecovery(
            recoveryRoot: Directory(spelling),
            retained: retainedSelection(),
            acquisition: acquisition,
          ),
          throwsPrepared(
            NewOwnerPreparedRetentionRejection.recoveryRootUnavailable,
          ),
          reason: spelling,
        );
        expect(
          reasonOf(
            storeFor(
              spelling,
            ).readPreparedRetainedRecovery(recoveryRoot: Directory(spelling)),
          ),
          NewOwnerPreparedRetentionRejection.recoveryRootUnavailable,
          reason: spelling,
        );
      }

      expect(File(journalPath()).readAsBytesSync(), envelopeBytes);
      expect(File(slotPath()).readAsBytesSync(), slotBytes);
      expect(targetCanary.readAsBytesSync(), targetCanaryBytes);
      expect(recoveryRootNames(), names);
      expectCanariesIntact();
    }, skip: Platform.isWindows ? 'symlinks need privileges on Windows' : null);

    test(
      'accepts harmless suffix spellings of an ordinary owned root',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);

        final snapshot = NewOwnerResetJournalFileStore(File(journalPath()))
            .prepareRetainedRecovery(
              recoveryRoot: Directory('${recoveryRoot.path}/./'),
              retained: retainedSelection(),
              acquisition: acquisition,
            );

        expect(snapshot.published, isTrue);
        expect(File(slotPath()).readAsBytesSync(), zip);
        expect(journalJson(), envelopeJson(zip));
        for (final spelling in [
          '${recoveryRoot.path}/',
          '${recoveryRoot.path}/.',
          '${recoveryRoot.path}/./',
        ]) {
          final result = readFromRootOnly(root: Directory(spelling));
          expect(reasonOf(result), isNull, reason: spelling);
          expect(
            (result as NewOwnerPreparedRetentionRetained).archiveBytes,
            zip,
            reason: spelling,
          );
        }
        expectCanariesIntact();
      },
    );
  });

  group('fresh reader', () {
    for (final wrapped in [false, true]) {
      test('reconstructs the recorded selection and exact bytes from the owned '
          'root alone (${wrapped ? 'wrapped' : 'flat'} package) and installs '
          'without the original bundle', () async {
        final zip = wrapped
            ? _skinZip(
                id: _skinId,
                root: 'studio-skin-main',
                files: {'src/style.css': 'body {}'},
              )
            : _skinZip(
                id: _skinId,
                files: {'assets/app.js': 'console.log("skin");'},
              );
        final acquisition = await acquire(zip);
        expect(prepare(acquisition).published, isTrue);

        final result = readFromRootOnly();

        expect(result, isA<NewOwnerPreparedRetentionRetained>());
        final read = result as NewOwnerPreparedRetentionRetained;
        expect(read.retained.skin!.skinId, _skinId);
        expect(read.retained.skin!.packageId, _assetKey);
        expect(read.package.byteLength, zip.length);
        expect(read.package.sha256Hex, sha256.convert(zip).toString());
        expect(read.archiveBytes, zip);

        final bundle = _MapAssetBundle({});
        final installer = newStorage(assets: bundle);
        final source = File(p.join(workspace.path, 'readback.zip'))
          ..writeAsBytesSync(read.archiveBytes);
        final installedSkinId = await installer.installFromPath(source.path);
        source.deleteSync();

        expect(installedSkinId, isNot(_skinId));
        expect(installedSkinId, startsWith('$_skinId--local-'));
        final skin = installer.getSkin(installedSkinId);
        expect(skin, isNotNull);
        expect(skin!.manifestId, _skinId);
        expect(
          File(p.join(skin.path, 'index.html')).readAsStringSync(),
          '<html>skin</html>',
        );
        final selection = await installer.resolveManagedSelectedSkin(
          installedSkinId,
        );
        expect(selection.status, ManagedSkinLookupStatus.resolved);
        expect(bundle.loads, isEmpty);
        expect(File(slotPath()).readAsBytesSync(), zip);
        expectCanariesIntact();
      });
    }

    test('returns a defensive copy of the retained bytes', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      prepare(acquisition);

      final first = readFromRootOnly() as NewOwnerPreparedRetentionRetained;
      first.archiveBytes[0] ^= 0xff;

      final again = readFromRootOnly() as NewOwnerPreparedRetentionRetained;
      expect(again.archiveBytes, zip);
    });

    test('reports explicit absence in an empty owned root', () {
      final result = readFromRootOnly();

      expect(
        reasonOf(result),
        NewOwnerPreparedRetentionRejection.envelopeAbsent,
      );
      expect(recoveryRoot.listSync(), isEmpty);
    });

    test(
      'bounds the marker read before decoding it and reads nothing else',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        prepare(acquisition);
        final operations = _FaultOperations()..failListingsFromCall = 99;
        File(journalPath()).writeAsStringSync(' ' * (100 * 1024));

        final result = readFromRootOnly(operations: operations);

        expect(
          reasonOf(result),
          NewOwnerPreparedRetentionRejection.envelopeExceedsBound,
        );
        expect(operations.readPaths, isNotEmpty);
        expect(
          operations.readPaths.every((path) => path == journalPath()),
          isTrue,
          reason: 'the slot was read for an envelope that was never decoded',
        );
        expect(
          operations.readBounds,
          everyElement(newOwnerRetainedPreparedEnvelopeMaxBytes),
        );
        expect(File(slotPath()).readAsBytesSync(), zip);
      },
    );

    test('rejects a changed, truncated or oversized retained slot without '
        'repairing it', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      prepare(acquisition);

      final tampered = Uint8List.fromList(zip);
      tampered[tampered.length - 1] ^= 0xff;
      writeSlot(tampered);
      final changed = readFromRootOnly();
      expect(
        reasonOf(changed),
        NewOwnerPreparedRetentionRejection.packageRejected,
      );
      expect(
        packageReasonOf(changed),
        NewOwnerRetainedSkinPackageRejection.slotDigestMismatch,
      );
      expect(File(slotPath()).readAsBytesSync(), tampered);

      writeSlot(Uint8List.fromList(zip.sublist(0, zip.length - 4)));
      final truncated = readFromRootOnly();
      expect(
        packageReasonOf(truncated),
        NewOwnerRetainedSkinPackageRejection.slotLengthMismatch,
      );

      final extended = Uint8List.fromList([...zip, 0x00]);
      writeSlot(extended);
      final oversized = readFromRootOnly();
      expect(
        packageReasonOf(oversized),
        NewOwnerRetainedSkinPackageRejection.slotExceedsBound,
      );
      expect(File(slotPath()).readAsBytesSync(), extended);

      File(slotPath()).deleteSync();
      final absent = readFromRootOnly();
      expect(
        packageReasonOf(absent),
        NewOwnerRetainedSkinPackageRejection.slotAbsent,
      );
      expect(File(journalPath()).existsSync(), isTrue);
    });

    test('rejects stale staging in either name even when both persisted '
        'contents verify', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      prepare(acquisition);
      File(stagingPath()).writeAsStringSync('interrupted-package');
      expect(
        packageReasonOf(readFromRootOnly()),
        NewOwnerRetainedSkinPackageRejection.stagingOccupied,
      );
      expect(File(stagingPath()).readAsStringSync(), 'interrupted-package');
      File(stagingPath()).deleteSync();

      File(journalStagingPath()).writeAsStringSync('interrupted-marker');
      expect(
        reasonOf(readFromRootOnly()),
        NewOwnerPreparedRetentionRejection.journalStagingOccupied,
      );
      expect(
        File(journalStagingPath()).readAsStringSync(),
        'interrupted-marker',
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
    });

    test('rejects an owned root that is absent, a file or a link', () async {
      final absent = Directory(p.join(workspace.path, 'absent'));
      final asFile = File(p.join(workspace.path, 'not-a-directory'))
        ..writeAsStringSync('file');
      final link = Link(p.join(workspace.path, 'linked'))
        ..createSync(recoveryRoot.path);

      for (final root in [
        absent,
        Directory(asFile.path),
        Directory(link.path),
      ]) {
        expect(
          reasonOf(readFromRootOnly(root: root)),
          NewOwnerPreparedRetentionRejection.recoveryRootUnavailable,
        );
      }
      expect(absent.existsSync(), isFalse);
      expectCanariesIntact();
    }, skip: Platform.isWindows ? 'symlinks need privileges on Windows' : null);

    test('fails closed when the injected seam cannot bound reads', () {
      final boundedOnly = NewOwnerResetJournalFileStore(
        File(journalPath()),
        operations: const _JournalFileOperationsOnly(),
      );

      expect(
        reasonOf(
          boundedOnly.readPreparedRetainedRecovery(recoveryRoot: recoveryRoot),
        ),
        NewOwnerPreparedRetentionRejection.boundedReadUnavailable,
      );
    });

    test('fails closed when the injected seam can bound reads but cannot list '
        'the owned root', () async {
      final store = NewOwnerResetJournalFileStore(
        File(journalPath()),
        operations: const _BoundedReadOnlyOperations(),
      );

      expect(
        reasonOf(
          store.readPreparedRetainedRecovery(recoveryRoot: recoveryRoot),
        ),
        NewOwnerPreparedRetentionRejection.directoryObservationUnavailable,
      );

      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      expect(
        () => store.prepareRetainedRecovery(
          recoveryRoot: recoveryRoot,
          retained: retainedSelection(),
          acquisition: acquisition,
        ),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.directoryObservationUnavailable,
        ),
      );
      expect(recoveryRoot.listSync(), isEmpty);
    });
  });

  group('strict v3 fixtures', () {
    late Uint8List zip;

    setUp(() {
      zip = _skinZip(id: _skinId);
      writeSlot(zip);
    });

    test(
      'rejects unknown, missing, mistyped and mismatched evidence',
      () async {
        final valid = envelopeJson(zip);
        final package = valid['package']! as Map<String, Object?>;
        final cases = <String, Object?>{
          'not an object': [1, 2, 3],
          'unknown top-level key': {...valid, 'stage': 'deletion'},
          'unknown package key': {
            ...valid,
            'package': {...package, 'path': '/tmp/skin.zip'},
          },
          'missing package': {...valid}..remove('package'),
          'missing digest': {
            ...valid,
            'package': {...package}..remove('sha256Hex'),
          },
          'v2 schema version': {...valid, 'schemaVersion': 2},
          'v1 schema version': {...valid, 'schemaVersion': 1},
          'reset state': {...valid, 'state': 'resetting'},
          'non-integer length': {
            ...valid,
            'package': {...package, 'byteLength': '${zip.length}'},
          },
          'zero length': {
            ...valid,
            'package': {...package, 'byteLength': 0},
          },
          'length beyond the package bound': {
            ...valid,
            'package': {
              ...package,
              'byteLength': newOwnerRetainedSkinPackageMaxBytes + 1,
            },
          },
          'uppercase digest': {
            ...valid,
            'package': {
              ...package,
              'sha256Hex': (package['sha256Hex']! as String).toUpperCase(),
            },
          },
          'short digest': {
            ...valid,
            'package': {...package, 'sha256Hex': 'abc'},
          },
          'mismatched skin identity': {
            ...valid,
            'package': {...package, 'skinId': _otherSourceId},
          },
          'mismatched package identity': {
            ...valid,
            'package': {...package, 'bundledAssetKey': _otherAssetKey},
          },
          'incomplete retained payload': {
            ...valid,
            'retained': {
              'preferredMachineId': null,
              'preferredScaleId': null,
              'skin': null,
            },
          },
          'retained payload without reconnect metadata': {
            ...valid,
            'retained': {
              'preferredMachineId': 'synthetic-machine-a',
              'preferredScaleId': 'usb-hds:any',
              'skin': {'skinId': _skinId, 'packageId': _assetKey},
              'machineMetadata': null,
              'scaleMetadata': null,
            },
          },
        };

        for (final entry in cases.entries) {
          writeJournalJson(entry.value);
          expect(
            reasonOf(readFromRootOnly()),
            NewOwnerPreparedRetentionRejection.envelopeUnreadable,
            reason: 'fixture "${entry.key}" was accepted',
          );
          expect(
            File(journalPath()).readAsStringSync(),
            jsonEncode(entry.value),
            reason: 'fixture "${entry.key}" was rewritten',
          );
        }
      },
    );

    test('reads a strict v3 fixture that matches the persisted bytes', () {
      writeJournalJson(envelopeJson(zip));

      final result = readFromRootOnly();

      expect(result, isA<NewOwnerPreparedRetentionRetained>());
      expect((result as NewOwnerPreparedRetentionRetained).archiveBytes, zip);
    });

    test('ordinary admission and ordinary mutation refuse a prepared envelope '
        'that this owner really published', () async {
      final acquisition = await acquire(zip);
      expect(prepare(acquisition).published, isTrue);
      final persisted = File(journalPath()).readAsStringSync();

      final generic = freshStore().read();
      expect(generic, isA<NewOwnerResetJournalUnreadable>());
      final admission = decideNewOwnerRecoveryAdmission(
        generic,
        processSessionId: 'process-1',
      );
      expect(admission.kind, NewOwnerRecoveryAdmission.uncertain);
      expect(admission.blocksNormalStartup, isTrue);

      final journal = NewOwnerResetJournal(
        freshStore(),
        processSessionId: 'process-1',
        authority: NewOwnerResetJournalLease(),
      );
      journal.load();
      expect(journal.record, isNull);
      expect(
        () => journal.beginReset(retained: retainedSelection()),
        throwsA(isA<NewOwnerResetJournalStateException>()),
      );
      expect(
        () => journal.acknowledgeHandoff(),
        throwsA(isA<NewOwnerResetJournalStateException>()),
      );
      expect(File(journalPath()).readAsStringSync(), persisted);
      expect(
        reasonOf(readFromRootOnly()),
        isNull,
        reason: 'the opt-in reader must still reconstruct the persisted state',
      );
    });

    test('the unchanged generic v1/v2 reader fails closed on v3 and ordinary '
        'admission stays uncertain without advancing a reset', () {
      writeJournalJson(envelopeJson(zip));

      final generic = freshStore().read();
      expect(generic, isA<NewOwnerResetJournalUnreadable>());
      expect(
        (generic as NewOwnerResetJournalUnreadable).reason,
        contains('unexpected field "package"'),
      );

      final admission = decideNewOwnerRecoveryAdmission(
        generic,
        processSessionId: 'process-1',
      );
      expect(admission.kind, NewOwnerRecoveryAdmission.uncertain);
      expect(admission.permitsNormalStartup, isFalse);
      expect(admission.blocksNormalStartup, isTrue);

      final journal = NewOwnerResetJournal(
        freshStore(),
        processSessionId: 'process-1',
        authority: NewOwnerResetJournalLease(),
      );
      journal.load();
      expect(journal.record, isNull);
      expect(
        () => journal.beginReset(retained: retainedSelection()),
        throwsA(isA<NewOwnerResetJournalStateException>()),
      );
      expect(
        () => journal.completeStage(NewOwnerResetStage.deletion),
        throwsA(isA<NewOwnerResetJournalStateException>()),
      );
      expect(
        File(journalPath()).readAsStringSync(),
        jsonEncode(envelopeJson(zip)),
      );
    });

    test('real v1 and v2 journal files stay readable for the ordinary reader '
        'and stay incomplete for this capability', () {
      final v2 = NewOwnerResetJournalRecord.resetting(
        stage: NewOwnerResetStage.deletion,
        retained: retainedSelection(),
      );
      writeJournalJson(v2.toJson());
      final v2Bytes = File(journalPath()).readAsStringSync();

      final generic = freshStore().read();
      expect(generic, isA<NewOwnerResetJournalPresent>());
      expect(
        (generic as NewOwnerResetJournalPresent).record.retained.toJson(),
        retainedSelection().toJson(),
      );
      expect(
        decideNewOwnerRecoveryAdmission(
          generic,
          processSessionId: 'process-1',
        ).kind,
        NewOwnerRecoveryAdmission.resetInProgress,
      );
      expect(
        reasonOf(readFromRootOnly()),
        NewOwnerPreparedRetentionRejection.envelopeUnreadable,
      );
      expect(File(journalPath()).readAsStringSync(), v2Bytes);

      writeJournalJson({
        'schemaVersion': 1,
        'state': 'resetting',
        'stage': 'deletion',
        'retained': {
          'preferredMachineId': null,
          'preferredScaleId': 'usb-hds:any',
          'skin': null,
        },
        'armedBySessionId': null,
      });
      final legacyBytes = File(journalPath()).readAsStringSync();
      expect(freshStore().read(), isA<NewOwnerResetJournalPresent>());
      expect(
        reasonOf(readFromRootOnly()),
        NewOwnerPreparedRetentionRejection.envelopeUnreadable,
      );
      expect(File(journalPath()).readAsStringSync(), legacyBytes);
    });
  });

  group('refusal before write', () {
    test('refuses an occupied journal staging name without writing or '
        'discarding it', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      File(journalStagingPath()).writeAsStringSync('interrupted-marker');
      final operations = _FaultOperations();

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.journalStagingOccupied,
        ),
      );
      expect(operations.stagedOpens, isEmpty);
      expect(recoveryRoot.listSync().map((e) => p.basename(e.path)), [
        'new-owner-reset-journal.json.tmp',
      ]);
      expect(
        File(journalStagingPath()).readAsStringSync(),
        'interrupted-marker',
      );
      expect(File(journalPath()).existsSync(), isFalse);
      expectNoDeletions(operations);
    });

    test('refuses an ASCII-case or non-ASCII alias of the journal staging name '
        'that the type lookup reports as absent', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final alias = p.join(
        recoveryRoot.path,
        'new-owner-reset-journal.JSON.tmp',
      );
      File(alias).writeAsStringSync('alias');
      final operations = _FaultOperations()
        ..notFoundTypePaths.add(journalStagingPath());

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.journalStagingOccupied,
        ),
      );
      expect(operations.stagedOpens, isEmpty);
      expect(File(alias).readAsStringSync(), 'alias');

      File(alias).deleteSync();
      final unicode = p.join(
        recoveryRoot.path,
        'new-owner-reset-journal.j\u017Fon.tmp',
      );
      File(unicode).writeAsStringSync('unicode-alias');
      expect(
        () => prepare(acquisition, operations: _FaultOperations()),
        throwsA(
          isA<NewOwnerPreparedRetentionException>().having(
            (error) => error.reason,
            'reason',
            anyOf(
              NewOwnerPreparedRetentionRejection.packageRejected,
              NewOwnerPreparedRetentionRejection.journalStagingOccupied,
            ),
          ),
        ),
      );
      expect(File(unicode).readAsStringSync(), 'unicode-alias');
      expect(File(journalPath()).existsSync(), isFalse);
    });

    test('refuses a recovery marker path that is not a regular file', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      Directory(journalPath()).createSync();
      final operations = _FaultOperations();

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.envelopeNotRegularEntity,
        ),
      );
      expect(Directory(journalPath()).existsSync(), isTrue);
      expect(operations.stagedOpens, isEmpty);
      expect(File(slotPath()).existsSync(), isFalse);
    });

    test('refuses when the owned root cannot be observed', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _FaultOperations()..failListingsFromCall = 0;

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.directoryEnumerationFailed,
        ),
      );
      expect(operations.stagedOpens, isEmpty);
      expect(File(slotPath()).existsSync(), isFalse);
      expect(File(journalPath()).existsSync(), isFalse);
    });

    test('refuses an envelope that would exceed the read bound before any '
        'write', () async {
      final longId = 'a' * (newOwnerRetainedPreparedEnvelopeMaxBytes + 1);
      final zip = _skinZip(id: longId);
      final acquisition = await acquire(zip, skinId: longId);
      final operations = _FaultOperations();

      expect(
        () => prepare(
          acquisition,
          retained: retainedSelection(skinId: longId),
          operations: operations,
        ),
        throwsPrepared(NewOwnerPreparedRetentionRejection.envelopeExceedsBound),
      );
      expect(recoveryRoot.listSync(), isEmpty);
      expect(operations.stagedOpens, isEmpty);
      expect(operations.writtenLengths, isEmpty);
      expect(operations.readPaths, isEmpty);
      expectCanariesIntact();
    });

    test('refuses a journal name that the type lookup reports absent but the '
        'trusted root lists', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      File(journalPath()).writeAsStringSync('{"hidden":true}');
      final operations = _FaultOperations()
        ..notFoundTypePaths.add(journalPath());

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.envelopePresenceUnresolved,
        ),
      );
      expect(File(journalPath()).readAsStringSync(), '{"hidden":true}');
      expect(operations.stagedOpens, isEmpty);
      expectNoDeletions(operations);
      expect(
        reasonOf(readFromRootOnly(operations: operations)),
        NewOwnerPreparedRetentionRejection.envelopePresenceUnresolved,
      );
      expect(File(journalPath()).readAsStringSync(), '{"hidden":true}');

      File(journalPath()).deleteSync();
      final alias = p.join(recoveryRoot.path, 'NEW-OWNER-RESET-JOURNAL.JSON');
      File(alias).writeAsStringSync('alias');
      final aliasOperations = _FaultOperations()
        ..notFoundTypePaths.add(journalPath());
      expect(
        () => prepare(acquisition, operations: aliasOperations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.envelopePresenceUnresolved,
        ),
      );
      expect(File(alias).readAsStringSync(), 'alias');
      expect(recoveryRootNames(), ['NEW-OWNER-RESET-JOURNAL.JSON']);
    });

    test('refuses existing v2, v1 and undecodable journal markers without '
        'writing', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final markers = <String, Object?>{
        'v2 reset record': NewOwnerResetJournalRecord.resetting(
          stage: NewOwnerResetStage.deletion,
          retained: retainedSelection(),
        ).toJson(),
        'v1 legacy record': {
          'schemaVersion': 1,
          'state': 'resetting',
          'stage': 'deletion',
          'retained': {
            'preferredMachineId': null,
            'preferredScaleId': 'usb-hds:any',
            'skin': null,
          },
          'armedBySessionId': null,
        },
      };

      for (final entry in markers.entries) {
        writeJournalJson(entry.value);
        final bytes = File(journalPath()).readAsStringSync();
        final operations = _FaultOperations();

        expect(
          () => prepare(acquisition, operations: operations),
          throwsPrepared(NewOwnerPreparedRetentionRejection.envelopeUnreadable),
          reason: entry.key,
        );
        expect(
          File(journalPath()).readAsStringSync(),
          bytes,
          reason: entry.key,
        );
        expect(File(slotPath()).existsSync(), isFalse, reason: entry.key);
        expect(operations.stagedOpens, isEmpty, reason: entry.key);
        expectNoDeletions(operations);
      }

      File(journalPath()).writeAsStringSync('{not json');
      final operations = _FaultOperations();
      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(NewOwnerPreparedRetentionRejection.envelopeUnreadable),
      );
      expect(File(journalPath()).readAsStringSync(), '{not json');
      expect(File(slotPath()).existsSync(), isFalse);
      expect(operations.stagedOpens, isEmpty);
      expectNoDeletions(operations);
    });
  });

  group('existing prepared envelope retries', () {
    test('an exact retry is read-only and verifies both persisted contents and '
        'both staged names', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      expect(prepare(acquisition).published, isTrue);
      final journalBytes = File(journalPath()).readAsStringSync();
      final operations = _FaultOperations();

      final retry = prepare(acquisition, operations: operations);

      expect(retry.published, isFalse);
      expect(operations.stagedOpens, isEmpty);
      expect(operations.renames, isEmpty);
      expectNoDeletions(operations);
      expect(File(journalPath()).readAsStringSync(), journalBytes);
      expect(File(slotPath()).readAsBytesSync(), zip);
    });

    test('an exact retry refuses a tampered slot, a missing slot and staging '
        'evidence without repairing any of them', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      prepare(acquisition);
      final journalBytes = File(journalPath()).readAsStringSync();

      final tampered = Uint8List.fromList(zip);
      tampered[tampered.length - 1] ^= 0xff;
      writeSlot(tampered);
      final operations = _FaultOperations();
      expect(
        () => prepare(acquisition, operations: operations),
        throwsA(
          isA<NewOwnerPreparedRetentionException>().having(
            (error) => error.packageRejection,
            'package rejection',
            NewOwnerRetainedSkinPackageRejection.slotDigestMismatch,
          ),
        ),
      );
      expect(File(slotPath()).readAsBytesSync(), tampered);
      expect(operations.stagedOpens, isEmpty);

      File(slotPath()).deleteSync();
      expect(
        () => prepare(acquisition),
        throwsPrepared(NewOwnerPreparedRetentionRejection.packageRejected),
      );
      expect(File(slotPath()).existsSync(), isFalse);

      writeSlot(zip);
      File(stagingPath()).writeAsStringSync('interrupted');
      expect(
        () => prepare(acquisition),
        throwsPrepared(NewOwnerPreparedRetentionRejection.packageRejected),
      );
      expect(File(stagingPath()).readAsStringSync(), 'interrupted');
      expect(File(journalPath()).readAsStringSync(), journalBytes);
    });

    test(
      'a different recorded envelope is refused without overwriting it',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        prepare(acquisition);
        final journalBytes = File(journalPath()).readAsStringSync();
        final operations = _FaultOperations();
        final otherAcquisition = await acquire(zip, assetKey: _otherAssetKey);

        expect(
          () => prepare(
            otherAcquisition,
            retained: retainedSelection(assetKey: _otherAssetKey),
            operations: operations,
          ),
          throwsPrepared(NewOwnerPreparedRetentionRejection.envelopeConflict),
        );
        expect(File(journalPath()).readAsStringSync(), journalBytes);
        expect(operations.stagedOpens, isEmpty);
        expectNoDeletions(operations);
      },
    );

    test('a slot-only interruption is orphan evidence for the ordinary reader '
        'and needs an explicit identical validated acquisition', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final store = freshStore();
      store.preserveRetainedSkinPackage(
        recoveryRoot: recoveryRoot,
        acquisition: acquisition,
      );

      final absent = freshStore().read();
      expect(absent, isA<NewOwnerResetJournalAbsent>());
      final admission = decideNewOwnerRecoveryAdmission(
        absent,
        processSessionId: 'process-1',
      );
      expect(admission.kind, NewOwnerRecoveryAdmission.normalStartup);
      expect(admission.permitsNormalStartup, isTrue);
      expect(File(journalPath()).existsSync(), isFalse);

      expect(
        reasonOf(readFromRootOnly()),
        NewOwnerPreparedRetentionRejection.envelopeAbsent,
      );
      final bundle = _MapAssetBundle({});
      final reacquiring = newStorage(assets: bundle);
      final second = await reacquiring.acquireCleanBundledSkinSource(
        skinId: _skinId,
        bundledAssetKey: _assetKey,
      );
      expect(
        second.status,
        CleanSkinSourceAcquisitionStatus.bundledManifestUnavailable,
      );
      final loadsBeforeRetry = List<String>.of(bundle.loads);

      final retry = prepare(acquisition);
      expect(retry.published, isTrue);
      expect(bundle.loads, loadsBeforeRetry);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(journalJson(), envelopeJson(zip));
    });
  });

  group('publication failure boundaries', () {
    test('a package staging failure publishes no envelope and keeps the '
        'staged package evidence', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);

      for (final configure in <void Function(_FaultOperations)>[
        (operations) => operations.failBytesPaths.add(stagingPath()),
        (operations) => operations.failFlushPaths.add(stagingPath()),
        (operations) => operations.failClosePaths.add(stagingPath()),
        (operations) => operations.failRenameTargets.add(slotPath()),
      ]) {
        if (File(stagingPath()).existsSync()) File(stagingPath()).deleteSync();
        final operations = _FaultOperations();
        configure(operations);

        expect(
          () => prepare(acquisition, operations: operations),
          throwsPrepared(NewOwnerPreparedRetentionRejection.packageRejected),
        );
        expect(File(journalPath()).existsSync(), isFalse);
        expect(File(journalStagingPath()).existsSync(), isFalse);
        expectNoDeletions(operations);
      }
    });

    test('a package rename that commits before reporting failure still '
        'publishes the verified envelope', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _FaultOperations()
        ..renameCommitsThenFailsTargets.add(slotPath());

      final snapshot = prepare(acquisition, operations: operations);

      expect(snapshot.published, isTrue);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(journalJson(), envelopeJson(zip));
    });

    test('a marker staging failure publishes nothing further and leaves every '
        'byte of evidence in place', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);

      for (final entry in <String, NewOwnerPreparedRetentionRejection>{
        'write': NewOwnerPreparedRetentionRejection.writeFailed,
        'flush': NewOwnerPreparedRetentionRejection.writeFailed,
        'close': NewOwnerPreparedRetentionRejection.writeFailed,
        'rename': NewOwnerPreparedRetentionRejection.publicationUnverified,
      }.entries) {
        if (File(journalStagingPath()).existsSync()) {
          File(journalStagingPath()).deleteSync();
        }
        if (File(journalPath()).existsSync()) File(journalPath()).deleteSync();
        final operations = _FaultOperations();
        switch (entry.key) {
          case 'write':
            operations.failBytesPaths.add(journalStagingPath());
          case 'flush':
            operations.failFlushPaths.add(journalStagingPath());
          case 'close':
            operations.failClosePaths.add(journalStagingPath());
          case 'rename':
            operations.failRenameTargets.add(journalPath());
        }

        expect(
          () => prepare(acquisition, operations: operations),
          throwsPrepared(entry.value),
          reason: 'a marker ${entry.key} failure was not refused',
        );
        expect(
          File(journalPath()).existsSync(),
          isFalse,
          reason: 'a marker ${entry.key} failure published a marker',
        );
        expect(
          File(slotPath()).readAsBytesSync(),
          zip,
          reason: 'a marker ${entry.key} failure disturbed the package',
        );
        expectNoDeletions(operations);
      }
    });

    test('a marker rename that copies and leaves staging is not reported as '
        'success and is not cleaned up', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _FaultOperations()
        ..renameLeavesStagingTargets.add(journalPath());

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.publicationUnverified,
        ),
      );
      expect(journalJson(), envelopeJson(zip));
      expect(
        File(journalStagingPath()).readAsStringSync(),
        File(journalPath()).readAsStringSync(),
      );
      expectNoDeletions(operations);
      expect(
        reasonOf(readFromRootOnly()),
        NewOwnerPreparedRetentionRejection.journalStagingOccupied,
      );
    });

    test('a marker rename that commits before reporting failure is verified as '
        'published', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _FaultOperations()
        ..renameCommitsThenFailsTargets.add(journalPath());

      final snapshot = prepare(acquisition, operations: operations);

      expect(snapshot.published, isTrue);
      expect(journalJson(), envelopeJson(zip));
      expect(File(journalStagingPath()).existsSync(), isFalse);
    });

    test(
      'a marker readback that differs is never reported as success',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final operations = _FaultOperations()
          ..corruptReadPaths.add(journalPath());

        expect(
          () => prepare(acquisition, operations: operations),
          throwsPrepared(
            NewOwnerPreparedRetentionRejection.publicationUnverified,
          ),
        );
        expect(File(journalPath()).existsSync(), isTrue);
        expectCanariesIntact();
        expectNoDeletions(operations);
      },
    );

    test('a marker rename fault that disturbs the package after publication is '
        'never reported as success and is not repaired', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final truncated = zip.sublist(0, zip.length - 4);
      final changed = Uint8List.fromList(zip);
      changed[changed.length - 1] ^= 0xff;
      final cases = <String, void Function()>{
        'truncates the published slot': () =>
            File(slotPath()).writeAsBytesSync(truncated),
        'removes the published slot': () => File(slotPath()).deleteSync(),
        'changes the published slot': () =>
            File(slotPath()).writeAsBytesSync(changed),
        'leaves package staging behind': () =>
            File(stagingPath()).writeAsStringSync('interrupted-package'),
      };

      for (final entry in cases.entries) {
        for (final path in [slotPath(), stagingPath(), journalPath()]) {
          if (File(path).existsSync()) File(path).deleteSync();
        }
        final operations = _FaultOperations()
          ..renameHooks[journalPath()] = entry.value;

        expect(
          () => prepare(acquisition, operations: operations),
          throwsPrepared(
            NewOwnerPreparedRetentionRejection.publicationUnverified,
          ),
          reason: entry.key,
        );
        expect(journalJson(), envelopeJson(zip), reason: entry.key);
        expectNoDeletions(operations);
        switch (entry.key) {
          case 'truncates the published slot':
            expect(File(slotPath()).readAsBytesSync(), truncated);
          case 'removes the published slot':
            expect(File(slotPath()).existsSync(), isFalse);
          case 'changes the published slot':
            expect(File(slotPath()).readAsBytesSync(), changed);
          case 'leaves package staging behind':
            expect(
              File(stagingPath()).readAsStringSync(),
              'interrupted-package',
            );
        }
      }
      expectCanariesIntact();
    });

    test('a final marker that is a link is not followed and is never reported '
        'as published', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final linkTarget = File(
        p.join(workspace.path, 'marker-link-target.json'),
      );
      final operations = _FaultOperations()
        ..renameHooks[journalPath()] = () {
          File(linkTarget.path)
              .writeAsBytesSync(File(journalPath()).readAsBytesSync());
          File(journalPath()).deleteSync();
          Link(journalPath()).createSync(linkTarget.path);
        };

      expect(
        () => prepare(acquisition, operations: operations),
        throwsPrepared(
          NewOwnerPreparedRetentionRejection.publicationUnverified,
        ),
      );
      expect(
        FileSystemEntity.typeSync(journalPath(), followLinks: false),
        FileSystemEntityType.link,
      );
      expect(
        jsonDecode(File(linkTarget.path).readAsStringSync()),
        envelopeJson(zip),
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
      expectNoDeletions(operations);
      expectCanariesIntact();
    });

    test('open failures at the package and marker staging names publish '
        'nothing further', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);

      final packageOpen = _FaultOperations()..failOpenPaths.add(stagingPath());
      expect(
        () => prepare(acquisition, operations: packageOpen),
        throwsA(
          isA<NewOwnerPreparedRetentionException>().having(
            (error) => error.packageRejection,
            'package rejection',
            NewOwnerRetainedSkinPackageRejection.writeFailed,
          ),
        ),
      );
      expect(recoveryRoot.listSync(), isEmpty);
      expectNoDeletions(packageOpen);

      final markerOpen = _FaultOperations()
        ..failOpenPaths.add(journalStagingPath());
      expect(
        () => prepare(acquisition, operations: markerOpen),
        throwsPrepared(NewOwnerPreparedRetentionRejection.writeFailed),
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(File(journalPath()).existsSync(), isFalse);
      expect(File(stagingPath()).existsSync(), isFalse);
      expectNoDeletions(markerOpen);
    });

    test('a package rename that copies and leaves staging publishes no '
        'envelope and repairs nothing', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _FaultOperations()
        ..renameCopiesThenFailsTargets.add(slotPath());

      expect(
        () => prepare(acquisition, operations: operations),
        throwsA(
          isA<NewOwnerPreparedRetentionException>().having(
            (error) => error.packageRejection,
            'package rejection',
            NewOwnerRetainedSkinPackageRejection.publicationUnverified,
          ),
        ),
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(File(stagingPath()).existsSync(), isTrue);
      expect(File(journalPath()).existsSync(), isFalse);
      expectNoDeletions(operations);
    });
  });
}

final class _JournalFileOperationsOnly
    implements NewOwnerResetJournalFileOperations {
  const _JournalFileOperationsOnly();

  static const NewOwnerResetJournalFileOperations _inner =
      IoNewOwnerResetJournalFileOperations();

  @override
  FileSystemEntityType typeSync(String path) => _inner.typeSync(path);

  @override
  List<int> readBytesSync(String path) => _inner.readBytesSync(path);

  @override
  int lengthSync(String path) => _inner.lengthSync(path);

  @override
  NewOwnerResetJournalStagedWrite openStaged(String path) =>
      _inner.openStaged(path);

  @override
  void renameSync(String from, String to) => _inner.renameSync(from, to);

  @override
  void deleteSync(String path) => _inner.deleteSync(path);
}

final class _BoundedReadOnlyOperations
    implements
        NewOwnerResetJournalFileOperations,
        NewOwnerResetJournalBoundedFileRead {
  const _BoundedReadOnlyOperations();

  static const NewOwnerResetJournalFileOperations _inner =
      IoNewOwnerResetJournalFileOperations();

  @override
  FileSystemEntityType typeSync(String path) => _inner.typeSync(path);

  @override
  List<int> readBytesSync(String path) => _inner.readBytesSync(path);

  @override
  int lengthSync(String path) => _inner.lengthSync(path);

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) =>
      (_inner as NewOwnerResetJournalBoundedFileRead).readBytesBoundedSync(
        path,
        maxBytes: maxBytes,
      );

  @override
  NewOwnerResetJournalStagedWrite openStaged(String path) =>
      _inner.openStaged(path);

  @override
  void renameSync(String from, String to) => _inner.renameSync(from, to);

  @override
  void deleteSync(String path) => _inner.deleteSync(path);
}
