import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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
const String _longSUnicodeSlotName = 'retained-\u017Fkin-package.zip';
const String _longSUnicodeStagingName =
    'retained-\u017Fkin-package.zip.staging';
const String _unrelatedNonAsciiName = 'caf\u00E9-note.txt';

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

bool _mayRestrictPermissions() {
  if (Platform.isWindows) return false;
  final result = Process.runSync('id', ['-u']);
  return result.exitCode == 0 && result.stdout.toString().trim() != '0';
}

final class _RecordingFileOperations
    implements
        NewOwnerResetJournalFileOperations,
        NewOwnerResetJournalBoundedFileRead,
        NewOwnerResetJournalDirectoryObservation {
  static const NewOwnerResetJournalFileOperations _inner =
      IoNewOwnerResetJournalFileOperations();

  bool failBytes = false;
  bool failFlush = false;
  bool failClose = false;
  bool failRename = false;
  bool renameCommitsThenFails = false;
  bool renameCopiesThenFails = false;
  int? failBoundedReadsAfter;
  bool corruptBoundedReads = false;

  final List<String> stagedOpens = [];
  final List<String> renames = [];
  final List<int> readBounds = [];
  final List<String> readPaths = [];
  int bytesHandedOut = 0;
  var _boundedReads = 0;

  @override
  FileSystemEntityType typeSync(String path) => _inner.typeSync(path);

  @override
  List<String> listEntryNamesSync(String path) =>
      (_inner as NewOwnerResetJournalDirectoryObservation).listEntryNamesSync(
        path,
      );

  @override
  List<int> readBytesSync(String path) => _inner.readBytesSync(path);

  @override
  int lengthSync(String path) => _inner.lengthSync(path);

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) {
    readBounds.add(maxBytes);
    readPaths.add(path);
    final failAfter = failBoundedReadsAfter;
    if (failAfter != null && _boundedReads >= failAfter) {
      throw const FileSystemException('injected bounded read failure');
    }
    final bytes = (_inner as NewOwnerResetJournalBoundedFileRead)
        .readBytesBoundedSync(path, maxBytes: maxBytes);
    _boundedReads++;
    if (corruptBoundedReads && bytes.isNotEmpty) {
      bytes[bytes.length - 1] ^= 0xff;
    }
    bytesHandedOut += bytes.length;
    return bytes;
  }

  @override
  NewOwnerResetJournalStagedWrite openStaged(String path) {
    stagedOpens.add(path);
    return _RecordingStagedWrite(this, _inner.openStaged(path));
  }

  @override
  void renameSync(String from, String to) {
    renames.add(to);
    if (renameCommitsThenFails) {
      _inner.renameSync(from, to);
      throw const FileSystemException('injected rename failure after commit');
    }
    if (renameCopiesThenFails) {
      File(to).writeAsBytesSync(File(from).readAsBytesSync());
      throw const FileSystemException('injected rename copy failure');
    }
    if (failRename) {
      throw const FileSystemException('injected rename failure');
    }
    _inner.renameSync(from, to);
  }

  @override
  void deleteSync(String path) => _inner.deleteSync(path);
}

final class _RecordingStagedWrite implements NewOwnerResetJournalStagedWrite {
  _RecordingStagedWrite(this._owner, this._inner);

  final _RecordingFileOperations _owner;
  final NewOwnerResetJournalStagedWrite _inner;

  @override
  void writeBytes(List<int> bytes) {
    if (_owner.failBytes) {
      throw const FileSystemException('injected byte-write failure');
    }
    _inner.writeBytes(bytes);
  }

  @override
  void flush() {
    if (_owner.failFlush) {
      throw const FileSystemException('injected flush failure');
    }
    _inner.flush();
  }

  @override
  void close() {
    _inner.close();
    if (_owner.failClose) {
      throw const FileSystemException('injected close failure');
    }
  }
}

final class _JournalOnlyFileOperations
    implements NewOwnerResetJournalFileOperations {
  static const NewOwnerResetJournalFileOperations _inner =
      IoNewOwnerResetJournalFileOperations();

  final List<String> unboundedReads = [];

  @override
  FileSystemEntityType typeSync(String path) => _inner.typeSync(path);

  @override
  List<int> readBytesSync(String path) {
    unboundedReads.add(path);
    return _inner.readBytesSync(path);
  }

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

final class _ObservingFileOperations
    implements
        NewOwnerResetJournalFileOperations,
        NewOwnerResetJournalBoundedFileRead,
        NewOwnerResetJournalDirectoryObservation {
  static const NewOwnerResetJournalFileOperations _inner =
      IoNewOwnerResetJournalFileOperations();

  final Set<String> notFoundTypePaths = {};
  int? failListingsFromCall;
  bool renameCopiesWithoutRemoving = false;
  String? renameReplacesStagingWith;

  final List<String> listingPaths = [];
  final List<String> stagedOpens = [];
  final List<String> renames = [];
  final List<String> deletes = [];
  final List<int> writtenLengths = [];
  int flushCalls = 0;
  int closeCalls = 0;

  int get listingCalls => listingPaths.length;

  @override
  FileSystemEntityType typeSync(String path) => notFoundTypePaths.contains(path)
      ? FileSystemEntityType.notFound
      : _inner.typeSync(path);

  @override
  List<String> listEntryNamesSync(String path) {
    listingPaths.add(path);
    final threshold = failListingsFromCall;
    if (threshold != null && listingPaths.length >= threshold) {
      throw FileSystemException('injected trusted root listing failure', path);
    }
    return (_inner as NewOwnerResetJournalDirectoryObservation)
        .listEntryNamesSync(path);
  }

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
  NewOwnerResetJournalStagedWrite openStaged(String path) {
    stagedOpens.add(path);
    return _ObservingStagedWrite(this, _inner.openStaged(path));
  }

  @override
  void renameSync(String from, String to) {
    renames.add(to);
    if (renameCopiesWithoutRemoving) {
      File(to).writeAsBytesSync(File(from).readAsBytesSync());
      return;
    }
    final replacement = renameReplacesStagingWith;
    if (replacement != null) {
      final bytes = File(from).readAsBytesSync();
      File(to).writeAsBytesSync(bytes);
      File(from).deleteSync();
      File(p.join(p.dirname(from), replacement)).writeAsBytesSync(bytes);
      return;
    }
    _inner.renameSync(from, to);
  }

  @override
  void deleteSync(String path) {
    deletes.add(path);
    _inner.deleteSync(path);
  }
}

final class _ObservingStagedWrite implements NewOwnerResetJournalStagedWrite {
  _ObservingStagedWrite(this._owner, this._inner);

  final _ObservingFileOperations _owner;
  final NewOwnerResetJournalStagedWrite _inner;

  @override
  void writeBytes(List<int> bytes) {
    _owner.writtenLengths.add(bytes.length);
    _inner.writeBytes(bytes);
  }

  @override
  void flush() {
    _owner.flushCalls++;
    _inner.flush();
  }

  @override
  void close() {
    _owner.closeCalls++;
    _inner.close();
  }
}

final class _UnobservableFileOperations
    implements
        NewOwnerResetJournalFileOperations,
        NewOwnerResetJournalBoundedFileRead {
  static const NewOwnerResetJournalFileOperations _inner =
      IoNewOwnerResetJournalFileOperations();

  final List<String> stagedOpens = [];
  final List<String> renames = [];
  final List<String> deletes = [];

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
  NewOwnerResetJournalStagedWrite openStaged(String path) {
    stagedOpens.add(path);
    return _inner.openStaged(path);
  }

  @override
  void renameSync(String from, String to) {
    renames.add(to);
    _inner.renameSync(from, to);
  }

  @override
  void deleteSync(String path) {
    deletes.add(path);
    _inner.deleteSync(path);
  }
}

bool _isCaseInsensitiveDirectory(Directory directory) {
  final probe = File(p.join(directory.path, 'case-sensitivity-probe'))
    ..writeAsStringSync('probe');
  final folded = File(p.join(directory.path, 'CASE-SENSITIVITY-PROBE'))
      .existsSync();
  probe.deleteSync();
  return folded;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory workspace;
  late Directory recoveryRoot;
  late Directory webUiDir;
  late SettingsController settings;
  late String journalCanary;
  late String liveRootCanary;

  String slotPath() =>
      p.join(recoveryRoot.path, newOwnerRetainedSkinPackageFileName);

  String stagingPath() =>
      p.join(recoveryRoot.path, newOwnerRetainedSkinPackageStagingFileName);

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.resetStatic();

    workspace = Directory.systemTemp.createTempSync('retained-package');
    recoveryRoot = Directory(p.join(workspace.path, 'recovery'))..createSync();
    webUiDir = Directory(p.join(workspace.path, 'web-ui'))..createSync();
    journalCanary = jsonEncode({
      'schemaVersion': 2,
      'state': 'resetting',
      'stage': 'restoration',
    });
    liveRootCanary = 'sqlite-canary';
    File(p.join(workspace.path, newOwnerResetJournalFileName))
        .writeAsStringSync(journalCanary);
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
        _manifestAssetKey: _utf8Bytes(const [_sourceId]),
        _sourceAssetKey(_sourceId): zip,
      }),
    );
    final acquisition = await storage.acquireCleanBundledSkinSource(
      skinId: skinId,
      bundledAssetKey: assetKey,
    );
    expect(acquisition.status, CleanSkinSourceAcquisitionStatus.acquired);
    return acquisition;
  }

  NewOwnerRetainedSkinPackageHandle handleFor(
    Uint8List bytes, {
    String skinId = _skinId,
    String assetKey = _assetKey,
  }) => NewOwnerRetainedSkinPackageHandle(
    skinId: skinId,
    bundledAssetKey: assetKey,
    byteLength: bytes.length,
    sha256Hex: sha256.convert(bytes).toString(),
  );

  NewOwnerResetJournalFileStore freshStore({
    NewOwnerResetJournalFileOperations? operations,
  }) => NewOwnerResetJournalFileStore(
    File(p.join(workspace.path, 'elsewhere', newOwnerResetJournalFileName)),
    operations: operations ?? const IoNewOwnerResetJournalFileOperations(),
  );

  NewOwnerRetainedSkinPackageSnapshot preserve(
    CleanSkinSourceAcquisition acquisition, {
    NewOwnerResetJournalFileOperations? operations,
  }) => freshStore(operations: operations).preserveRetainedSkinPackage(
    recoveryRoot: recoveryRoot,
    acquisition: acquisition,
  );

  NewOwnerRetainedSkinPackageReadResult read(
    NewOwnerRetainedSkinPackageHandle expected, {
    NewOwnerResetJournalFileOperations? operations,
    Directory? root,
  }) => freshStore(operations: operations).readRetainedSkinPackage(
    recoveryRoot: root ?? recoveryRoot,
    expected: expected,
  );

  String? rejectionOf(Object? result) => switch (result) {
    NewOwnerRetainedSkinPackageRejected(:final reason) => reason.name,
    _ => null,
  };

  List<String> recoveryRootNames() =>
      recoveryRoot.listSync().map((entity) => p.basename(entity.path)).toList()
        ..sort();

  void expectCanariesIntact() {
    expect(
      File(p.join(workspace.path, newOwnerResetJournalFileName))
          .readAsStringSync(),
      journalCanary,
      reason: 'the reset journal canary changed',
    );
    expect(
      File(p.join(workspace.path, 'streamline_bridge.sqlite'))
          .readAsStringSync(),
      liveRootCanary,
      reason: 'the live-root canary changed',
    );
  }

  Matcher throwsRejection(NewOwnerRetainedSkinPackageRejection reason) =>
      throwsA(
        isA<NewOwnerRetainedSkinPackageException>().having(
          (error) => error.reason,
          'reason',
          reason,
        ),
      );

  group('publishing an acquired package', () {
    test('stores the exact acquired bytes in one fixed slot and returns an '
        'explicit handle', () async {
      final zip = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'console.log("skin");'},
      );
      final acquisition = await acquire(zip);

      final snapshot = preserve(acquisition);

      expect(snapshot.bytesPublished, isTrue);
      expect(snapshot.handle.skinId, _skinId);
      expect(snapshot.handle.bundledAssetKey, _assetKey);
      expect(snapshot.handle.byteLength, zip.length);
      expect(snapshot.handle.sha256Hex, handleFor(zip).sha256Hex);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(File(stagingPath()).existsSync(), isFalse);
      expect(recoveryRootNames(), [newOwnerRetainedSkinPackageFileName]);
      expectCanariesIntact();
    });

    test('stores a single-wrapper package unchanged', () async {
      final zip = _skinZip(
        id: _skinId,
        root: 'studio-skin-main',
        files: {'src/style.css': 'body {}'},
      );
      final acquisition = await acquire(zip);

      final snapshot = preserve(acquisition);

      expect(snapshot.bytesPublished, isTrue);
      expect(snapshot.handle.byteLength, zip.length);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    });

    test('refuses a source acquisition that was not successful', () async {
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

      expect(
        () => preserve(rejected),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.sourceNotAcquired),
      );
      expect(recoveryRoot.listSync(), isEmpty);
    });
  });

  group('identical retry', () {
    test('verifies the existing bytes instead of staging them again', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      expect(preserve(acquisition).bytesPublished, isTrue);
      final operations = _RecordingFileOperations()..failBytes = true;

      final retry = preserve(acquisition, operations: operations);

      expect(retry.bytesPublished, isFalse);
      expect(operations.stagedOpens, isEmpty, reason: 'bytes were restaged');
      expect(File(slotPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    });

    test('retries without the original asset bundle', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      expect(preserve(acquisition).bytesPublished, isTrue);

      final unavailable = _MapAssetBundle({});
      final reacquiring = newStorage(assets: unavailable);
      final second = await reacquiring.acquireCleanBundledSkinSource(
        skinId: _skinId,
        bundledAssetKey: _assetKey,
      );
      expect(
        second.status,
        CleanSkinSourceAcquisitionStatus.bundledManifestUnavailable,
      );
      final loadsBeforeRetry = List<String>.of(unavailable.loads);

      final retry = preserve(acquisition);

      expect(retry.bytesPublished, isFalse);
      expect(
        unavailable.loads,
        loadsBeforeRetry,
        reason: 'the retry read the build assets again',
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
    });
  });

  group('conflicts and interrupted state', () {
    test('refuses different bytes already in the fixed slot without '
        'overwriting them', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final conflicting = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'different'},
      );
      File(slotPath()).writeAsBytesSync(conflicting);
      final operations = _RecordingFileOperations();

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.slotConflict),
      );
      expect(File(slotPath()).readAsBytesSync(), conflicting);
      expect(operations.stagedOpens, isEmpty, reason: 'evidence was restaged');
      expect(File(stagingPath()).existsSync(), isFalse);
      expectCanariesIntact();
    });

    test('refuses a shorter slot without overwriting it', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final shorter = Uint8List.fromList(zip.sublist(0, zip.length - 8));
      File(slotPath()).writeAsBytesSync(shorter);

      expect(
        () => preserve(acquisition),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.slotConflict),
      );
      expect(File(slotPath()).readAsBytesSync(), shorter);
    });

    test('preserves stale staging as evidence even when the slot matches '
        'nothing', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      File(stagingPath()).writeAsStringSync('interrupted-staged-bytes');
      final operations = _RecordingFileOperations();

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.stagingOccupied),
      );
      expect(
        File(stagingPath()).readAsStringSync(),
        'interrupted-staged-bytes',
      );
      expect(File(slotPath()).existsSync(), isFalse);
      expect(operations.stagedOpens, isEmpty);
      expectCanariesIntact();
    });

    test('refuses a non-regular entity in the fixed slot', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      Directory(slotPath()).createSync();

      expect(
        () => preserve(acquisition),
        throwsRejection(
          NewOwnerRetainedSkinPackageRejection.slotNotRegularEntity,
        ),
      );
      expect(Directory(slotPath()).existsSync(), isTrue);
      expect(recoveryRootNames(), [newOwnerRetainedSkinPackageFileName]);
    });

    test('refuses a symlinked slot without following it', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final target = File(p.join(workspace.path, 'outside.zip'))
        ..writeAsBytesSync(Uint8List(4));
      Link(slotPath()).createSync(target.path);

      expect(
        () => preserve(acquisition),
        throwsRejection(
          NewOwnerRetainedSkinPackageRejection.slotNotRegularEntity,
        ),
      );
      expect(
        rejectionOf(read(handleFor(zip))),
        NewOwnerRetainedSkinPackageRejection.slotNotRegularEntity.name,
      );
      expect(File(target.path).readAsBytesSync(), Uint8List(4));
    }, skip: Platform.isWindows ? 'symlinks need privileges on Windows' : null);

    test('reports an unreadable slot instead of replacing it', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      File(slotPath()).writeAsBytesSync(zip);
      Process.runSync('chmod', ['000', slotPath()]);
      addTearDown(() {
        if (File(slotPath()).existsSync()) {
          Process.runSync('chmod', ['600', slotPath()]);
        }
      });

      expect(
        () => preserve(acquisition),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.slotUnreadable),
      );
      Process.runSync('chmod', ['600', slotPath()]);
      expect(File(slotPath()).readAsBytesSync(), zip);
    }, skip: _mayRestrictPermissions() ? null : 'needs non-root filesystem');
  });

  group('bounded reads', () {
    test(
      'fails closed when the injected operations cannot bound a read',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final operations = _JournalOnlyFileOperations();

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.boundedReadUnavailable,
          ),
        );
        expect(
          rejectionOf(read(handleFor(zip), operations: operations)),
          NewOwnerRetainedSkinPackageRejection.boundedReadUnavailable.name,
        );
        expect(
          operations.unboundedReads,
          isEmpty,
          reason: 'unbounded read used',
        );
        expect(recoveryRoot.listSync(), isEmpty);
        expectCanariesIntact();
      },
    );

    test('reads the slot with exactly the expected byte bound', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      preserve(acquisition);
      final operations = _RecordingFileOperations();

      final result = read(handleFor(zip), operations: operations);

      expect(result, isA<NewOwnerRetainedSkinPackageBytes>());
      expect((result as NewOwnerRetainedSkinPackageBytes).archiveBytes, zip);
      expect(operations.readBounds, [zip.length]);
      expect(operations.readPaths, [slotPath()]);
      expect(operations.bytesHandedOut, zip.length);
    });

    test(
      'refuses an oversized slot without handing out the extra bytes',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        preserve(acquisition);
        File(slotPath()).writeAsBytesSync([...zip, 0x00, 0x01]);
        final operations = _RecordingFileOperations();

        final result = read(handleFor(zip), operations: operations);

        expect(
          rejectionOf(result),
          NewOwnerRetainedSkinPackageRejection.slotExceedsBound.name,
        );
        expect(operations.readBounds, [zip.length]);
        expect(operations.bytesHandedOut, 0, reason: 'oversized bytes escaped');
      },
    );
  });

  group('fresh reader', () {
    test('reads back exact bytes with an independent handle and installs them '
        'through the normal installer', () async {
      final zip = _skinZip(
        id: _skinId,
        files: {'assets/app.js': 'console.log("skin");'},
      );
      final acquisition = await acquire(zip);
      expect(preserve(acquisition).bytesPublished, isTrue);

      final expected = handleFor(zip);
      final bundle = _MapAssetBundle({});
      final installer = newStorage(assets: bundle);
      final result = read(expected);

      expect(result, isA<NewOwnerRetainedSkinPackageBytes>());
      final bytes = (result as NewOwnerRetainedSkinPackageBytes).archiveBytes;
      expect(bytes, zip);

      final source = File(p.join(workspace.path, 'readback.zip'))
        ..writeAsBytesSync(bytes);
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
      expect(bundle.loads, isEmpty, reason: 'installing reread build assets');

      final selection = await installer.resolveManagedSelectedSkin(
        installedSkinId,
      );
      expect(selection.status, ManagedSkinLookupStatus.resolved);
      expect(selection.directoryName, installedSkinId);
      expect(selection.canonicalPath, isNotNull);
      expect(
        bundle.loads,
        isEmpty,
        reason: 'resolving the installed package reread build assets',
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
    });

    test(
      'returns a defensive copy that cannot alter the retained bytes',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        preserve(acquisition);

        final first = read(handleFor(zip)) as NewOwnerRetainedSkinPackageBytes;
        final exposed = first.archiveBytes;
        exposed[0] ^= 0xff;

        expect(first.archiveBytes, zip);
        final again = read(handleFor(zip)) as NewOwnerRetainedSkinPackageBytes;
        expect(again.archiveBytes, zip);
        expect(File(slotPath()).readAsBytesSync(), zip);
      },
    );

    test('reports explicit absence in an empty recovery root', () {
      final zip = _skinZip(id: _skinId);

      final result = read(handleFor(zip));

      expect(
        rejectionOf(result),
        NewOwnerRetainedSkinPackageRejection.slotAbsent.name,
      );
      expect(recoveryRoot.listSync(), isEmpty);
    });

    test('rejects retained bytes that changed in place', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      preserve(acquisition);
      final tampered = Uint8List.fromList(zip);
      tampered[tampered.length - 1] ^= 0xff;
      File(slotPath()).writeAsBytesSync(tampered);

      final result = read(handleFor(zip));

      expect(
        rejectionOf(result),
        NewOwnerRetainedSkinPackageRejection.slotDigestMismatch.name,
      );
      expect(File(slotPath()).readAsBytesSync(), tampered);
    });

    test('rejects a truncated slot', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      preserve(acquisition);
      File(slotPath()).writeAsBytesSync(zip.sublist(0, zip.length - 4));

      final result = read(handleFor(zip));

      expect(
        rejectionOf(result),
        NewOwnerRetainedSkinPackageRejection.slotLengthMismatch.name,
      );
    });

    test('rejects stale staging even when the slot verifies', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      preserve(acquisition);
      File(stagingPath()).writeAsStringSync('interrupted');

      final result = read(handleFor(zip));

      expect(
        rejectionOf(result),
        NewOwnerRetainedSkinPackageRejection.stagingOccupied.name,
      );
      expect(File(stagingPath()).readAsStringSync(), 'interrupted');
    });

    test('rejects a recovery root that is absent, a file or a link', () async {
      final zip = _skinZip(id: _skinId);
      final absent = Directory(p.join(workspace.path, 'absent'));
      final asFile = File(p.join(workspace.path, 'not-a-directory'))
        ..writeAsStringSync('file');

      expect(
        rejectionOf(read(handleFor(zip), root: absent)),
        NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable.name,
      );
      expect(
        rejectionOf(read(handleFor(zip), root: Directory(asFile.path))),
        NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable.name,
      );
      expect(absent.existsSync(), isFalse);
      expectCanariesIntact();
    });

    test('rejects a symlinked recovery root', () async {
      final zip = _skinZip(id: _skinId);
      final root = Link(p.join(workspace.path, 'linked-recovery'))
        ..createSync(recoveryRoot.path);

      expect(
        rejectionOf(read(handleFor(zip), root: Directory(root.path))),
        NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable.name,
      );
      expect(recoveryRoot.listSync(), isEmpty);
    }, skip: Platform.isWindows ? 'symlinks need privileges on Windows' : null);
  });

  group('recovery root boundary', () {
    test('refuses separator and terminal dot spellings of a linked recovery '
        'root for both retained entrypoints', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final link = Link(p.join(workspace.path, 'linked-spellings'))
        ..createSync(recoveryRoot.path);
      final targetCanary = File(p.join(recoveryRoot.path, 'target-canary.txt'))
        ..writeAsStringSync('target');

      expect(preserve(acquisition).bytesPublished, isTrue);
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
          rejectionOf(read(handleFor(zip), root: Directory(spelling))),
          NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable.name,
          reason: spelling,
        );
        expect(
          () => freshStore().preserveRetainedSkinPackage(
            recoveryRoot: Directory(spelling),
            acquisition: acquisition,
          ),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable,
          ),
          reason: spelling,
        );
      }

      expect(File(slotPath()).readAsBytesSync(), slotBytes);
      expect(targetCanary.readAsBytesSync(), targetCanaryBytes);
      expect(recoveryRootNames(), names);
      expectCanariesIntact();
    }, skip: Platform.isWindows ? 'symlinks need privileges on Windows' : null);

    test('refuses raw parent components in a recovery root spelling without '
        'touching either directory', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final link = Link(p.join(workspace.path, 'linked-parent'))
        ..createSync(recoveryRoot.path);
      final targetCanary = File(p.join(recoveryRoot.path, 'target-canary.txt'))
        ..writeAsStringSync('target');

      expect(preserve(acquisition).bytesPublished, isTrue);
      final slotBytes = File(slotPath()).readAsBytesSync();
      final targetCanaryBytes = targetCanary.readAsBytesSync();
      final names = recoveryRootNames();

      for (final spelling in [
        p.join(recoveryRoot.path, '..', p.basename(recoveryRoot.path)),
        p.join(link.path, '..', p.basename(recoveryRoot.path)),
        p.join(recoveryRoot.path, '.', '..', p.basename(recoveryRoot.path)),
      ]) {
        expect(
          rejectionOf(read(handleFor(zip), root: Directory(spelling))),
          NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable.name,
          reason: spelling,
        );
        expect(
          () => freshStore().preserveRetainedSkinPackage(
            recoveryRoot: Directory(spelling),
            acquisition: acquisition,
          ),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable,
          ),
          reason: spelling,
        );
      }

      expect(File(slotPath()).readAsBytesSync(), slotBytes);
      expect(targetCanary.readAsBytesSync(), targetCanaryBytes);
      expect(recoveryRootNames(), names);
      expectCanariesIntact();
    }, skip: Platform.isWindows ? 'symlinks need privileges on Windows' : null);

    test(
      'accepts harmless suffix spellings of an ordinary recovery root',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);

        final snapshot = freshStore().preserveRetainedSkinPackage(
          recoveryRoot: Directory('${recoveryRoot.path}/./'),
          acquisition: acquisition,
        );

        expect(snapshot.bytesPublished, isTrue);
        expect(File(slotPath()).readAsBytesSync(), zip);
        expect(File(stagingPath()).existsSync(), isFalse);
        for (final spelling in [
          '${recoveryRoot.path}/',
          '${recoveryRoot.path}/.',
          '${recoveryRoot.path}/./',
        ]) {
          final result = read(handleFor(zip), root: Directory(spelling));
          expect(rejectionOf(result), isNull, reason: spelling);
          expect(
            (result as NewOwnerRetainedSkinPackageBytes).archiveBytes,
            zip,
            reason: spelling,
          );
        }
        expect(recoveryRootNames(), [newOwnerRetainedSkinPackageFileName]);
        expectCanariesIntact();
      },
    );
  });

  group('staged write and publication failures', () {
    test(
      'a byte-write failure keeps staged evidence and never publishes',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final operations = _RecordingFileOperations()..failBytes = true;

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(NewOwnerRetainedSkinPackageRejection.writeFailed),
        );
        expect(File(stagingPath()).existsSync(), isTrue);
        expect(File(slotPath()).existsSync(), isFalse);
        expect(operations.renames, isEmpty);
        expect(recoveryRootNames(), [
          newOwnerRetainedSkinPackageStagingFileName,
        ]);
        expectCanariesIntact();
      },
    );

    test('a flush failure keeps staged evidence and never publishes', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _RecordingFileOperations()..failFlush = true;

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.writeFailed),
      );
      expect(File(stagingPath()).existsSync(), isTrue);
      expect(File(slotPath()).existsSync(), isFalse);
      expect(File(stagingPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    });

    test('a close failure keeps staged evidence and never publishes', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _RecordingFileOperations()..failClose = true;

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.writeFailed),
      );
      expect(File(stagingPath()).readAsBytesSync(), zip);
      expect(File(slotPath()).existsSync(), isFalse);
      expect(operations.renames, isEmpty);
      expectCanariesIntact();
    });

    test(
      'a rename failure is unverified, not successful, and keeps evidence',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final operations = _RecordingFileOperations()..failRename = true;

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.publicationUnverified,
          ),
        );
        expect(File(slotPath()).existsSync(), isFalse);
        expect(File(stagingPath()).readAsBytesSync(), zip);
        expect(operations.renames, [slotPath()]);
        expectCanariesIntact();
      },
    );

    test('a rename that commits before reporting failure is verified as '
        'published', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _RecordingFileOperations()
        ..renameCommitsThenFails = true;

      final snapshot = preserve(acquisition, operations: operations);

      expect(snapshot.bytesPublished, isTrue);
      expect(snapshot.handle.sha256Hex, handleFor(zip).sha256Hex);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(File(stagingPath()).existsSync(), isFalse);
      expectCanariesIntact();
    });

    test('a rename that copies into the slot but leaves staging behind is not '
        'reported as success', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _RecordingFileOperations()
        ..renameCopiesThenFails = true;

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(
          NewOwnerRetainedSkinPackageRejection.publicationUnverified,
        ),
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(File(stagingPath()).readAsBytesSync(), zip);
      expect(
        rejectionOf(read(handleFor(zip))),
        NewOwnerRetainedSkinPackageRejection.stagingOccupied.name,
      );
      expect(File(stagingPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    });

    test(
      'a readback failure after publication is not reported as success',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final operations = _RecordingFileOperations()
          ..failBoundedReadsAfter = 0;

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.publicationUnverified,
          ),
        );
        expect(File(slotPath()).readAsBytesSync(), zip);
        expectCanariesIntact();
      },
    );

    test('a readback that does not match is not reported as success', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _RecordingFileOperations()..corruptBoundedReads = true;

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(
          NewOwnerRetainedSkinPackageRejection.publicationUnverified,
        ),
      );
      expect(File(slotPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    });
  });

  group('absence corroboration', () {
    test(
      'refuses an ambiguous final slot observed only as a parent entry',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        const canaryBytes = 'unclassified-slot-canary';
        File(slotPath()).writeAsStringSync(canaryBytes);
        final operations = _ObservingFileOperations()
          ..notFoundTypePaths.add(slotPath());

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.slotPresenceUnresolved,
          ),
        );
        expect(
          File(slotPath()).readAsStringSync(),
          canaryBytes,
          reason: 'the ambiguous slot entry was overwritten',
        );
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(
          operations.writtenLengths,
          isEmpty,
          reason: 'bytes were written',
        );
        expect(operations.renames, isEmpty, reason: 'a rename was attempted');
        expect(operations.deletes, isEmpty, reason: 'deletion was attempted');
        expect(operations.listingPaths, [recoveryRoot.path, recoveryRoot.path]);
        expect(File(stagingPath()).existsSync(), isFalse);
        expectCanariesIntact();
      },
    );

    test(
      'never reports slotAbsent for an ambiguous final slot on readback',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        expect(preserve(acquisition).bytesPublished, isTrue);
        final operations = _ObservingFileOperations()
          ..notFoundTypePaths.add(slotPath());

        final result = read(handleFor(zip), operations: operations);

        expect(
          rejectionOf(result),
          NewOwnerRetainedSkinPackageRejection.slotPresenceUnresolved.name,
        );
        expect(operations.listingPaths, [recoveryRoot.path, recoveryRoot.path]);
        expect(operations.stagedOpens, isEmpty);
        expect(File(slotPath()).readAsBytesSync(), zip);
        expectCanariesIntact();
      },
    );

    test(
      'refuses an ambiguous staging entry observed only as a parent entry',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        const stagedBytes = 'unclassified-staging-canary';
        File(stagingPath()).writeAsStringSync(stagedBytes);
        final operations = _ObservingFileOperations()
          ..notFoundTypePaths.add(stagingPath());

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(NewOwnerRetainedSkinPackageRejection.stagingOccupied),
        );
        expect(
          File(stagingPath()).readAsStringSync(),
          stagedBytes,
          reason: 'the ambiguous staging evidence was overwritten',
        );
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        expect(File(slotPath()).existsSync(), isFalse);

        final reader = _ObservingFileOperations()
          ..notFoundTypePaths.add(stagingPath());
        final result = read(handleFor(zip), operations: reader);

        expect(
          rejectionOf(result),
          NewOwnerRetainedSkinPackageRejection.stagingOccupied.name,
        );
        expect(File(stagingPath()).readAsStringSync(), stagedBytes);
        expect(reader.stagedOpens, isEmpty);
        expectCanariesIntact();
      },
    );

    test(
      'fails closed when the trusted recovery root cannot be enumerated',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final operations = _ObservingFileOperations()..failListingsFromCall = 1;

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.directoryEnumerationFailed,
          ),
        );
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        expect(recoveryRoot.listSync(), isEmpty);
        expectCanariesIntact();
      },
    );

    test(
      'throws when a later enumeration fails after a real listing',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        const unrelatedName = 'unrelated-canary.txt';
        final unrelated = File(p.join(recoveryRoot.path, unrelatedName))
          ..writeAsStringSync('unrelated');
        final operations = _ObservingFileOperations()..failListingsFromCall = 2;

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.directoryEnumerationFailed,
          ),
        );
        expect(operations.listingCalls, 2);
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        expect(unrelated.readAsStringSync(), 'unrelated');
        expect(recoveryRootNames(), [unrelatedName]);
        expectCanariesIntact();
      },
    );

    test('never reports slotAbsent when the trusted recovery root cannot be '
        'enumerated', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      preserve(acquisition);
      final operations = _ObservingFileOperations()..failListingsFromCall = 1;

      final result = read(handleFor(zip), operations: operations);

      expect(
        rejectionOf(result),
        NewOwnerRetainedSkinPackageRejection.directoryEnumerationFailed.name,
      );
      expect(operations.stagedOpens, isEmpty);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    });

    test('never reports slotAbsent when the trusted recovery root cannot be '
        'searched', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      expect(preserve(acquisition).bytesPublished, isTrue);
      Process.runSync('chmod', ['000', recoveryRoot.path]);
      addTearDown(() {
        if (recoveryRoot.existsSync()) {
          Process.runSync('chmod', ['700', recoveryRoot.path]);
        }
      });

      expect(
        FileSystemEntity.typeSync(slotPath(), followLinks: false),
        FileSystemEntityType.notFound,
        reason:
            'the type lookup did not reproduce its lossy notFound for a '
            'present entry',
      );
      final result = read(handleFor(zip));

      expect(
        rejectionOf(result),
        NewOwnerRetainedSkinPackageRejection.directoryEnumerationFailed.name,
      );
      Process.runSync('chmod', ['700', recoveryRoot.path]);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    }, skip: _mayRestrictPermissions() ? null : 'needs non-root filesystem');

    test(
      'refuses to publish when the trusted recovery root cannot be searched',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        Process.runSync('chmod', ['000', recoveryRoot.path]);
        addTearDown(() {
          if (recoveryRoot.existsSync()) {
            Process.runSync('chmod', ['700', recoveryRoot.path]);
          }
        });
        final operations = _ObservingFileOperations();

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.directoryEnumerationFailed,
          ),
        );
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        Process.runSync('chmod', ['700', recoveryRoot.path]);
        expect(recoveryRoot.listSync(), isEmpty);
        expectCanariesIntact();
      },
      skip: _mayRestrictPermissions() ? null : 'needs non-root filesystem',
    );

    test('fails closed when the injected operations cannot observe directory '
        'entries', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _UnobservableFileOperations();

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(
          NewOwnerRetainedSkinPackageRejection.directoryObservationUnavailable,
        ),
      );
      expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
      expect(operations.renames, isEmpty);
      expect(operations.deletes, isEmpty);
      expect(recoveryRoot.listSync(), isEmpty);

      final result = read(handleFor(zip), operations: operations);

      expect(
        rejectionOf(result),
        NewOwnerRetainedSkinPackageRejection
            .directoryObservationUnavailable
            .name,
      );
      expect(operations.stagedOpens, isEmpty);
      expectCanariesIntact();
    });

    test('does not report success when the trusted recovery root cannot be '
        're-observed after publication', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _ObservingFileOperations()..failListingsFromCall = 3;

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(
          NewOwnerRetainedSkinPackageRejection.publicationUnverified,
        ),
      );
      expect(operations.listingCalls, 3);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expect(File(stagingPath()).existsSync(), isFalse);
      expectCanariesIntact();
    });

    test(
      'does not report success when staging survives an apparently successful '
      'publication',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final operations = _ObservingFileOperations()
          ..renameCopiesWithoutRemoving = true
          ..notFoundTypePaths.add(stagingPath());

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.publicationUnverified,
          ),
        );
        expect(operations.listingCalls, 3);
        expect(File(slotPath()).readAsBytesSync(), zip);
        expect(
          File(stagingPath()).readAsBytesSync(),
          zip,
          reason: 'the staging evidence was discarded',
        );
        expectCanariesIntact();
      },
    );

    test(
      'refuses a case-variant slot name the type lookup reports as absent',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final canaryBytes = Uint8List.fromList(
          List<int>.filled(zip.length, 0x5a),
        );
        final canary = File(
          p.join(recoveryRoot.path, 'Retained-Skin-Package.zip'),
        )..writeAsBytesSync(canaryBytes);
        final operations = _ObservingFileOperations()
          ..notFoundTypePaths.add(slotPath());

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            NewOwnerRetainedSkinPackageRejection.slotPresenceUnresolved,
          ),
        );
        expect(canary.readAsBytesSync(), canaryBytes);
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        expect(operations.listingPaths, [recoveryRoot.path, recoveryRoot.path]);
        expectCanariesIntact();
      },
    );

    test(
      'refuses a case-variant final slot name instead of publishing',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        final caseInsensitive = _isCaseInsensitiveDirectory(recoveryRoot);
        final canary =
            File(p.join(recoveryRoot.path, 'Retained-Skin-Package.zip'))
              ..writeAsBytesSync(
                Uint8List.fromList(List<int>.filled(zip.length, 0x5a)),
              );
        final operations = _ObservingFileOperations();

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(
            caseInsensitive
                ? NewOwnerRetainedSkinPackageRejection.slotConflict
                : NewOwnerRetainedSkinPackageRejection.slotPresenceUnresolved,
          ),
        );
        expect(
          canary.readAsBytesSync(),
          Uint8List.fromList(List<int>.filled(zip.length, 0x5a)),
          reason: 'the case-variant slot entry was overwritten',
        );
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        expectCanariesIntact();
      },
    );

    test(
      'never treats a case-variant slot name as absent on readback',
      () async {
        final zip = _skinZip(id: _skinId);
        final caseInsensitive = _isCaseInsensitiveDirectory(recoveryRoot);
        final canaryBytes = Uint8List.fromList(
          List<int>.filled(zip.length, 0x5a),
        );
        final canary = File(
          p.join(recoveryRoot.path, 'Retained-Skin-Package.zip'),
        )..writeAsBytesSync(canaryBytes);

        final result = read(handleFor(zip));

        expect(
          rejectionOf(result),
          caseInsensitive
              ? NewOwnerRetainedSkinPackageRejection.slotDigestMismatch.name
              : NewOwnerRetainedSkinPackageRejection
                    .slotPresenceUnresolved
                    .name,
        );
        expect(canary.readAsBytesSync(), canaryBytes);
        expectCanariesIntact();
      },
    );

    test('refuses to publish beside a long-s slot alias the type lookup reports as '
        'absent', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      const canaryBytes = 'unclassified-long-s-slot-canary';
      final canary = File(p.join(recoveryRoot.path, _longSUnicodeSlotName))
        ..writeAsStringSync(canaryBytes);
      final operations = _ObservingFileOperations()
        ..notFoundTypePaths.add(slotPath());

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.stagingOccupied),
      );
      expect(
        canary.readAsStringSync(),
        canaryBytes,
        reason: 'the long-s slot alias was overwritten',
      );
      expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
      expect(operations.writtenLengths, isEmpty, reason: 'bytes were written');
      expect(operations.renames, isEmpty, reason: 'a rename was attempted');
      expect(operations.deletes, isEmpty, reason: 'deletion was attempted');
      expect(operations.listingPaths, [recoveryRoot.path]);
      expect(recoveryRootNames(), [_longSUnicodeSlotName]);
      expectCanariesIntact();
    });

    test(
      'never reports slotAbsent for a long-s slot alias on readback',
      () async {
        final zip = _skinZip(id: _skinId);
        const canaryBytes = 'unclassified-long-s-readback-canary';
        final canary = File(p.join(recoveryRoot.path, _longSUnicodeSlotName))
          ..writeAsStringSync(canaryBytes);
        final operations = _ObservingFileOperations()
          ..notFoundTypePaths.add(slotPath());

        final result = read(handleFor(zip), operations: operations);

        expect(
          rejectionOf(result),
          NewOwnerRetainedSkinPackageRejection.stagingOccupied.name,
        );
        expect(canary.readAsStringSync(), canaryBytes);
        expect(operations.stagedOpens, isEmpty);
        expect(operations.listingPaths, [recoveryRoot.path]);
        expectCanariesIntact();
      },
    );

    test('refuses to publish beside a long-s staging alias the type lookup reports '
        'as absent', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      const canaryBytes = 'unclassified-long-s-staging-canary';
      final canary = File(p.join(recoveryRoot.path, _longSUnicodeStagingName))
        ..writeAsStringSync(canaryBytes);
      final operations = _ObservingFileOperations()
        ..notFoundTypePaths.add(stagingPath());

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(NewOwnerRetainedSkinPackageRejection.stagingOccupied),
      );
      expect(
        canary.readAsStringSync(),
        canaryBytes,
        reason: 'the long-s staging alias was overwritten',
      );
      expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
      expect(operations.writtenLengths, isEmpty, reason: 'bytes were written');
      expect(operations.renames, isEmpty, reason: 'a rename was attempted');
      expect(operations.deletes, isEmpty, reason: 'deletion was attempted');
      expect(operations.listingPaths, [recoveryRoot.path]);
      expect(recoveryRootNames(), [_longSUnicodeStagingName]);
      expectCanariesIntact();

      final reader = _ObservingFileOperations()
        ..notFoundTypePaths.add(stagingPath());
      expect(
        rejectionOf(read(handleFor(zip), operations: reader)),
        NewOwnerRetainedSkinPackageRejection.stagingOccupied.name,
      );
      expect(canary.readAsStringSync(), canaryBytes);
      expect(reader.stagedOpens, isEmpty);
      expectCanariesIntact();
    });

    test('does not report success when a long-s staging alias survives '
        'publication', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _ObservingFileOperations()
        ..renameReplacesStagingWith = _longSUnicodeStagingName
        ..notFoundTypePaths.add(stagingPath());

      expect(
        () => preserve(acquisition, operations: operations),
        throwsRejection(
          NewOwnerRetainedSkinPackageRejection.publicationUnverified,
        ),
      );
      expect(
        File(slotPath()).readAsBytesSync(),
        zip,
        reason: 'the published bytes did not match the intended package',
      );
      expect(
        File(p.join(recoveryRoot.path, _longSUnicodeStagingName))
            .readAsBytesSync(),
        zip,
        reason: 'the long-s staging alias was discarded',
      );
      expect(operations.listingCalls, 3);
      expectCanariesIntact();
    });

    test(
      'fails closed for an unrelated non-ASCII entry name in the trusted root',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        const canaryBytes = 'unrelated-non-ascii-canary';
        final canary = File(p.join(recoveryRoot.path, _unrelatedNonAsciiName))
          ..writeAsStringSync(canaryBytes);
        final operations = _ObservingFileOperations();

        expect(
          () => preserve(acquisition, operations: operations),
          throwsRejection(NewOwnerRetainedSkinPackageRejection.stagingOccupied),
        );
        expect(
          canary.readAsStringSync(),
          canaryBytes,
          reason: 'the unrelated non-ASCII entry was deleted or overwritten',
        );
        expect(operations.stagedOpens, isEmpty, reason: 'staging was opened');
        expect(
          operations.writtenLengths,
          isEmpty,
          reason: 'bytes were written',
        );
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        expect(File(slotPath()).existsSync(), isFalse);
        expect(recoveryRootNames(), [_unrelatedNonAsciiName]);
        expectCanariesIntact();
      },
    );

    test('observes the trusted root entries for a genuine absence', () async {
      final zip = _skinZip(id: _skinId);
      final acquisition = await acquire(zip);
      final operations = _ObservingFileOperations();

      final snapshot = preserve(acquisition, operations: operations);

      expect(snapshot.bytesPublished, isTrue);
      expect(operations.listingPaths, [
        recoveryRoot.path,
        recoveryRoot.path,
        recoveryRoot.path,
      ]);
      expect(operations.renames, [slotPath()]);
      expect(operations.deletes, isEmpty);
      expect(File(slotPath()).readAsBytesSync(), zip);
      expectCanariesIntact();
    });

    test(
      'observes the trusted root entries for an identical verified retry',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        expect(preserve(acquisition).bytesPublished, isTrue);
        final operations = _ObservingFileOperations();

        final retry = preserve(acquisition, operations: operations);

        expect(retry.bytesPublished, isFalse);
        expect(operations.stagedOpens, isEmpty, reason: 'bytes were restaged');
        expect(operations.renames, isEmpty);
        expect(operations.deletes, isEmpty);
        expect(operations.listingPaths, [recoveryRoot.path]);
        expect(File(slotPath()).readAsBytesSync(), zip);
        expectCanariesIntact();
      },
    );

    test(
      'publishes and retries identically beside an unrelated ASCII entry',
      () async {
        final zip = _skinZip(id: _skinId);
        final acquisition = await acquire(zip);
        const unrelatedName = 'unrelated-ascii-note.txt';
        final unrelated = File(p.join(recoveryRoot.path, unrelatedName))
          ..writeAsStringSync('unrelated-ascii');
        final operations = _ObservingFileOperations();

        final snapshot = preserve(acquisition, operations: operations);

        expect(snapshot.bytesPublished, isTrue);
        expect(operations.listingPaths, [
          recoveryRoot.path,
          recoveryRoot.path,
          recoveryRoot.path,
        ]);
        expect(operations.renames, [slotPath()]);
        expect(File(slotPath()).readAsBytesSync(), zip);
        expect(unrelated.readAsStringSync(), 'unrelated-ascii');

        final retryOperations = _ObservingFileOperations();
        final retry = preserve(acquisition, operations: retryOperations);

        expect(retry.bytesPublished, isFalse);
        expect(
          retryOperations.stagedOpens,
          isEmpty,
          reason: 'bytes were restaged',
        );
        expect(retryOperations.renames, isEmpty);
        expect(retryOperations.listingPaths, [recoveryRoot.path]);
        expect(unrelated.readAsStringSync(), 'unrelated-ascii');
        expect(recoveryRootNames(), [
          newOwnerRetainedSkinPackageFileName,
          unrelatedName,
        ]);
        expectCanariesIntact();
      },
    );
  });
}
