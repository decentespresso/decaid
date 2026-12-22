import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import 'helpers/mock_settings_service.dart';

const _sourcesAsset = 'skin_sources.json';
const _bundledManifestAsset = 'assets/bundled_skins/manifest.json';
const _stagingDirName = '.webui-install-staging';
const _journalName = 'transaction.json';
const _metadataFileName = '.rea_metadata.json';
const _remoteBundledRegistryName = '.remote_bundled_registry.json';
const _assetRegistryName = '.bundled_asset_registry.json';
const _detachedRecoveryName = '.detached_recovery.json';
const _url = 'https://example.com/alpha.zip';

class _TransactionStorage extends WebUIStorage {
  _TransactionStorage(super.settingsController, {super.webUIDir});

  @override
  Future<List<RemoteUpdateItemResult>> checkRemoteBundledSkins() async =>
      const [];
}

class _MoveHookStorage extends _TransactionStorage {
  _MoveHookStorage(super.settingsController, {super.webUIDir});

  Future<void> Function(Directory source, Directory destination)? afterMove;

  @override
  Future<void> moveSkinDirectory(
    Directory source,
    Directory destination,
  ) async {
    await super.moveSkinDirectory(source, destination);
    final hook = afterMove;
    if (hook != null) {
      await hook(source, destination);
    }
  }
}

class _GatedCommitStorage extends _TransactionStorage {
  _GatedCommitStorage(super.settingsController, {super.webUIDir});

  final moved = Completer<void>();
  final gate = Completer<void>();
  final contenderStaged = Completer<void>();
  final commitEvents = <String>[];
  int _stagedCount = 0;
  bool _armed = false;

  void gateAfterCandidateMove() {
    _armed = true;
  }

  @override
  Future<void> copySkinFiles(Directory source, Directory destination) async {
    await super.copySkinFiles(source, destination);
    commitEvents.add('staged-${++_stagedCount}');
    if (_stagedCount == 2 && !contenderStaged.isCompleted) {
      contenderStaged.complete();
    }
  }

  @override
  Future<void> moveSkinDirectory(
    Directory source,
    Directory destination,
  ) async {
    await super.moveSkinDirectory(source, destination);
    final published = 'published-${p.basename(destination.path)}';
    if (_armed && p.basename(source.path).startsWith('candidate_')) {
      _armed = false;
      commitEvents
        ..add(published)
        ..add('commit-held');
      if (!moved.isCompleted) moved.complete();
      await gate.future;
      commitEvents.add('commit-released');
      return;
    }
    commitEvents.add(published);
  }
}

class _InterruptedRestoreStorage extends _TransactionStorage {
  _InterruptedRestoreStorage(super.settingsController, {super.webUIDir});

  bool failPreviousRestore = true;
  bool failRemovedRestore = false;
  bool failAfterCandidateMove = false;

  @override
  Future<void> moveSkinDirectory(
    Directory source,
    Directory destination,
  ) async {
    final name = p.basename(source.path);
    if (failAfterCandidateMove && name.startsWith('candidate_')) {
      failAfterCandidateMove = false;
      await super.moveSkinDirectory(source, destination);
      throw const FileSystemException(
        'simulated interruption after publication',
      );
    }
    if (failPreviousRestore && name.startsWith('previous_')) {
      throw const FileSystemException('simulated restore failure');
    }
    if (failRemovedRestore && name.startsWith('removed_')) {
      throw const FileSystemException('simulated removal restore failure');
    }
    await super.moveSkinDirectory(source, destination);
  }
}

class _FailingDefaultSkinService extends MockSettingsService {
  bool failNextDefaultSkinWrite = false;

  @override
  Future<void> setDefaultSkinId(String skinId) async {
    if (failNextDefaultSkinWrite) {
      failNextDefaultSkinWrite = false;
      throw const FileSystemException(
        'simulated selection persistence failure',
      );
    }
    await super.setDefaultSkinId(skinId);
  }
}

Future<Object?> _capture(Future<void> Function() action) =>
    action().then<Object?>((_) => null, onError: (Object error) => error);

Map<String, Object?> _metadata(String skinId, String sourceUrl) => {
  'skinId': skinId,
  'sourceUrl': sourceUrl,
  'installedAt': '2026-01-01T00:00:00.000',
  'lastChecked': '2026-01-02T00:00:00.000',
};

void _installSkin(
  Directory root,
  String id, {
  String? directory,
  String version = '1.0.0',
  String? html,
}) {
  final skinDirectory = Directory('${root.path}/${directory ?? id}')
    ..createSync(recursive: true);
  File(
    '${skinDirectory.path}/skin-manifest.json',
  ).writeAsStringSync(jsonEncode({'id': id, 'name': id, 'version': version}));
  File('${skinDirectory.path}/index.html')
      .writeAsStringSync('<html>${html ?? '$id-$version'}</html>');
}

void _writeMetadataFile(Directory root, Map<String, Object?> metadata) {
  File('${root.path}/$_metadataFileName')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(metadata));
}

Map<String, dynamic> _readMetadataFile(Directory root) =>
    jsonDecode(File('${root.path}/$_metadataFileName').readAsStringSync())
        as Map<String, dynamic>;

void _writeRemoteBundledRegistry(Directory root, List<String> skinIds) {
  File('${root.path}/$_remoteBundledRegistryName')
      .writeAsStringSync(jsonEncode(skinIds));
}

List<int> _skinZip(String id, String version, {String? html}) {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        '$id/skin-manifest.json',
        jsonEncode({'id': id, 'name': id, 'version': version}),
      ),
    )
    ..addFile(
      ArchiveFile.string(
        '$id/index.html',
        '<html>${html ?? '$id-$version'}</html>',
      ),
    );
  return ZipEncoder().encode(archive);
}

Future<void> _installRemoteSkin(
  WebUIStorage storage,
  String id,
  String url, {
  String version = '1.0.0',
  String etag = 'etag-1',
}) async {
  final bytes = _skinZip(id, version);
  await http.runWithClient(
    () => storage.installFromUrl(url),
    () => MockClient((request) async {
      if (request.url.toString() != url) {
        return http.Response('', 404);
      }
      return http.Response.bytes(bytes, 200, headers: {'etag': etag});
    }),
  );
}

void _copyTree(Directory source, Directory destination) {
  destination.createSync(recursive: true);
  for (final entity in source.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    final target = p.join(destination.path, name);
    if (entity is Directory) {
      _copyTree(entity, Directory(target));
    } else if (entity is File) {
      File(target).writeAsBytesSync(entity.readAsBytesSync());
    } else if (entity is Link) {
      Link(target).createSync(entity.targetSync());
    }
  }
}

Map<String, Object?> _journal({
  required String operation,
  required String skinId,
  required bool committed,
  required String selectionBefore,
  String? candidateName,
  String? previousName,
  String? removedName,
  required bool hadDestination,
  String? candidateDigest,
  Map<String, String?>? metadataFiles,
  Map<String, Object?>? publicationMarker,
}) => {
  'version': 1,
  'operation': operation,
  'skinId': skinId,
  'committed': committed,
  'selectionBefore': selectionBefore,
  'candidateName': candidateName,
  'previousName': previousName,
  'removedName': removedName,
  'hadDestination': hadDestination,
  'candidateDigest': candidateDigest,
  'metadataFiles':
      metadataFiles ??
      {
        _metadataFileName: null,
        _remoteBundledRegistryName: null,
        _assetRegistryName: null,
        _detachedRecoveryName: null,
      },
  'publicationMarker': publicationMarker,
};

void _writeJournal(Directory root, Map<String, Object?> journal) {
  final staging = Directory('${root.path}/$_stagingDirName')
    ..createSync(recursive: true);
  File('${staging.path}/$_journalName')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(journal));
}

List<String> _stagingEntries(Directory root) {
  final staging = Directory('${root.path}/$_stagingDirName');
  if (!staging.existsSync()) return const [];
  return staging.listSync().map((entity) => p.basename(entity.path)).toList()
    ..sort();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpRoot;
  late Directory tempRoot;
  late Directory root;

  setUp(() {
    tmpRoot = Directory.systemTemp.createTempSync('webui_installation_tx');
    tempRoot = Directory('${tmpRoot.path}/tmp')..createSync();
    root = Directory('${tmpRoot.path}/web-ui')..createSync(recursive: true);
    rootBundle.evict(_sourcesAsset);
    rootBundle.evict(_bundledManifestAsset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final key = const StringCodec().decodeMessage(message);
          if (key != _sourcesAsset && key != _bundledManifestAsset) return null;
          return ByteData.sublistView(
            Uint8List.fromList(utf8.encode(jsonEncode(const <Object>[]))),
          );
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempRoot.path,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    rootBundle.evict(_sourcesAsset);
    rootBundle.evict(_bundledManifestAsset);
    if (tmpRoot.existsSync()) tmpRoot.deleteSync(recursive: true);
  });

  Future<SettingsController> newSettings([MockSettingsService? service]) async {
    final settings = SettingsController(service ?? MockSettingsService());
    await settings.loadSettings();
    return settings;
  }

  Future<_TransactionStorage> openStorage({
    WebUIStorage? storage,
    SettingsController? settings,
  }) async {
    final opened =
        storage ??
        _TransactionStorage(settings ?? await newSettings(), webUIDir: root);
    await opened.initialize(downloadRemote: false);
    return opened is _TransactionStorage
        ? opened
        : throw StateError('unexpected storage type');
  }

  Future<void> updateAlpha(
    WebUIStorage storage, {
    String version = '2.0.0',
    String html = 'alpha-2',
    String etag = 'etag-2',
  }) async {
    final bytes = _skinZip('alpha', version, html: html);
    await http.runWithClient(
      () => storage.installFromUrl(_url),
      () => MockClient((request) async {
        if (request.url.toString() != _url) {
          return http.Response('', 404);
        }
        return http.Response.bytes(bytes, 200, headers: {'etag': etag});
      }),
    );
  }

  test('corrupt durable skin metadata fails initialization instead of being '
      'accepted as empty', () async {
    File('${root.path}/$_metadataFileName').writeAsStringSync('{invalid');

    await expectLater(openStorage(), throwsA(isA<FormatException>()));
  });

  test('a replacement interrupted after moving the old copy aside restores '
      'the old installation before scanning', () async {
    _installSkin(root, 'alpha', version: '1.0.0', html: 'alpha-1');
    _writeMetadataFile(root, {
      'alpha': {
        ..._metadata('alpha', _url),
        'installedVersion': '1.0.0',
        'etag': 'etag-1',
      },
    });
    final settings = await newSettings();
    await settings.setDefaultSkinId('alpha');
    final storage = _MoveHookStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    late Directory snapshot;
    storage.afterMove = (source, destination) async {
      if (p.basename(source.path) != 'alpha') return;
      snapshot = Directory('${tmpRoot.path}/snapshot_aside');
      _copyTree(root, snapshot);
      throw const FileSystemException('simulated interruption');
    };

    await expectLater(
      updateAlpha(storage),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    expect(_stagingEntries(root), isEmpty);

    final recovered = await openStorage(
      storage: _TransactionStorage(settings, webUIDir: snapshot),
    );

    expect(recovered.getSkin('alpha')?.version, '1.0.0');
    expect(
      File('${snapshot.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    expect(_readMetadataFile(snapshot)['alpha']['etag'], 'etag-1');
    expect(_readMetadataFile(snapshot)['alpha']['installedVersion'], '1.0.0');
    expect(settings.defaultSkinId, 'alpha');
    expect(_stagingEntries(snapshot), isEmpty);
  });

  test('a replacement interrupted after publishing new files restores the '
      'old files and provenance before scanning', () async {
    _installSkin(root, 'alpha', version: '1.0.0', html: 'alpha-1');
    _writeMetadataFile(root, {
      'alpha': {
        ..._metadata('alpha', _url),
        'installedVersion': '1.0.0',
        'etag': 'etag-1',
      },
    });
    final settings = await newSettings();
    await settings.setDefaultSkinId('alpha');
    final storage = _MoveHookStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);

    late Directory snapshot;
    storage.afterMove = (source, destination) async {
      if (!p.basename(source.path).startsWith('candidate_')) return;
      snapshot = Directory('${tmpRoot.path}/snapshot_published');
      _copyTree(root, snapshot);
      throw const FileSystemException('simulated interruption');
    };

    await expectLater(
      updateAlpha(storage),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    expect(_readMetadataFile(root)['alpha']['etag'], 'etag-1');
    expect(_stagingEntries(root), isEmpty);

    final recovered = await openStorage(
      storage: _TransactionStorage(settings, webUIDir: snapshot),
    );

    expect(recovered.getSkin('alpha')?.version, '1.0.0');
    expect(
      File('${snapshot.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    expect(_readMetadataFile(snapshot)['alpha']['etag'], 'etag-1');
    expect(_readMetadataFile(snapshot)['alpha']['installedVersion'], '1.0.0');
    expect(settings.defaultSkinId, 'alpha');
    expect(_stagingEntries(snapshot), isEmpty);
  });

  test('a metadata persistence failure aborts an install without replacing '
      'the installed copy', () async {
    _installSkin(root, 'alpha', version: '1.0.0', html: 'alpha-1');
    _writeMetadataFile(root, {
      'alpha': {
        ..._metadata('alpha', _url),
        'installedVersion': '1.0.0',
        'etag': 'etag-1',
      },
    });
    final settings = await newSettings();
    await settings.setDefaultSkinId('alpha');
    final storage = await openStorage(settings: settings);
    final metadataFile = File('${root.path}/$_metadataFileName');
    metadataFile.deleteSync();
    Directory(metadataFile.path).createSync();

    await expectLater(
      updateAlpha(storage),
      throwsA(isA<FileSystemException>()),
    );

    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    expect(
      jsonDecode(
        File('${root.path}/alpha/skin-manifest.json').readAsStringSync(),
      )['version'],
      '1.0.0',
    );
    expect(_stagingEntries(root), isEmpty);
  });

  test('concurrent installs serialize their short metadata commit without '
      'holding the commit lock across downloads', () async {
    final settings = await newSettings();
    final storage = _GatedCommitStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    final alphaBytes = _skinZip('alpha', '1.0.0');
    final betaBytes = _skinZip('beta', '1.0.0');
    final betaDownloadStarted = Completer<void>();
    var betaCompleted = false;
    storage.gateAfterCandidateMove();

    final alphaUrl = 'https://example.com/alpha.zip';
    final betaUrl = 'https://example.com/beta.zip';
    final alphaInstall = http.runWithClient(
      () => storage.installFromUrl(alphaUrl),
      () => MockClient((request) async {
        expect(request.url.toString(), alphaUrl);
        return http.Response.bytes(alphaBytes, 200, headers: {'etag': 'a-1'});
      }),
    );
    await storage.moved.future;
    final betaInstall = http.runWithClient(
      () async {
        await storage.installFromUrl(betaUrl);
        betaCompleted = true;
      },
      () => MockClient((request) async {
        expect(request.url.toString(), betaUrl);
        if (!betaDownloadStarted.isCompleted) betaDownloadStarted.complete();
        return http.Response.bytes(betaBytes, 200, headers: {'etag': 'b-1'});
      }),
    );
    await betaDownloadStarted.future;
    await storage.contenderStaged.future;
    expect(
      storage.commitEvents.where((event) => event.startsWith('published-')),
      hasLength(1),
      reason: 'only the first installation publishes while its commit is held',
    );
    expect(storage.commitEvents.sublist(2), [
      'commit-held',
      'staged-2',
    ], reason: 'the second download and staging run under the held commit');
    expect(
      storage.installedSkins.where((skin) => skin.manifestId == 'beta'),
      isEmpty,
      reason: 'the second commit waits for the first shared commit',
    );
    expect(betaCompleted, isFalse);

    storage.gate.complete();
    await Future.wait([alphaInstall, betaInstall]);
    expect(betaCompleted, isTrue);
    final alphaId = storage.installedSkins
        .singleWhere((skin) => skin.manifestId == 'alpha')
        .id;
    final betaId = storage.installedSkins
        .singleWhere((skin) => skin.manifestId == 'beta')
        .id;
    expect(storage.commitEvents, [
      'staged-1',
      'published-$alphaId',
      'commit-held',
      'staged-2',
      'commit-released',
      'published-$betaId',
    ], reason: 'the second publication only follows the first commit release');
    expect(storage.getSkin(alphaId)?.version, '1.0.0');
    expect(storage.getSkin(betaId)?.version, '1.0.0');
    final metadata = _readMetadataFile(root);
    expect(metadata.keys.toSet(), {alphaId, betaId});
    expect(metadata[alphaId]['sourceUrl'], alphaUrl);
    expect(metadata[alphaId]['etag'], 'a-1');
    expect(metadata[betaId]['sourceUrl'], betaUrl);
    expect(metadata[betaId]['etag'], 'b-1');
    expect(_stagingEntries(root), isEmpty);
  });

  test('removing the selected installation persists the canonical '
      'deterministic fallback across restart', () async {
    _installSkin(root, 'streamline.js', version: '0.2.28');
    _installSkin(root, 'zeta', version: '1.0.0');
    final service = MockSettingsService();
    final settings = await newSettings(service);
    await settings.setDefaultSkinId('zeta');
    final storage = await openStorage(settings: settings);
    expect(storage.defaultSkin?.id, 'zeta');

    await storage.removeSkin('zeta');

    expect(settings.defaultSkinId, 'streamline.js');
    expect(Directory('${root.path}/zeta').existsSync(), isFalse);
    expect(File('${root.path}/streamline.js/index.html').existsSync(), isTrue);
    final reloadedSettings = await newSettings(service);
    expect(reloadedSettings.defaultSkinId, 'streamline.js');
    final reloaded = await openStorage(settings: reloadedSettings);
    expect(reloaded.defaultSkin?.id, 'streamline.js');
    expect(reloaded.getSkin('zeta'), isNull);
    expect(_stagingEntries(root), isEmpty);
  });

  test('removing the selected installation prefers a bundled skin over '
      'lexicographically earlier ordinary skins', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'bundled-skin', version: '1.0.0');
    _installSkin(root, 'zeta', version: '1.0.0');
    _writeRemoteBundledRegistry(root, ['bundled-skin']);
    final service = MockSettingsService();
    final settings = await newSettings(service);
    await settings.setDefaultSkinId('zeta');
    final storage = await openStorage(settings: settings);
    expect(storage.getSkin('bundled-skin')?.isBundled, isTrue);

    await storage.removeSkin('zeta');

    expect(settings.defaultSkinId, 'bundled-skin');
    final reloaded = await openStorage(settings: await newSettings(service));
    expect(reloaded.defaultSkin?.id, 'bundled-skin');
  });

  test('removing the selected installation chooses the stable first id '
      'within the same fallback rank', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'beta', version: '1.0.0');
    final settings = await newSettings();
    await settings.setDefaultSkinId('beta');
    final storage = await openStorage(settings: settings);

    await storage.removeSkin('beta');

    expect(settings.defaultSkinId, 'alpha');
  });

  test('a selection queued behind a removal rejects the stale id and keeps '
      'the removal fallback', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'zeta', version: '1.0.0');
    final service = MockSettingsService();
    final settings = await newSettings(service);
    await settings.setDefaultSkinId('zeta');
    final storage = _MoveHookStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    final removalPaused = Completer<void>();
    final releaseRemoval = Completer<void>();
    storage.afterMove = (source, destination) async {
      if (p.basename(source.path) == 'zeta' &&
          p.basename(destination.path).startsWith('removed_')) {
        if (!removalPaused.isCompleted) removalPaused.complete();
        await releaseRemoval.future;
      }
    };

    final removal = storage.removeSkin('zeta');
    await removalPaused.future;
    final selection = _capture(() => storage.setDefaultSkin('zeta'));
    var selectionSettled = false;
    unawaited(
      selection.then<void>((_) {
        selectionSettled = true;
      }),
    );
    await pumpEventQueue();
    expect(
      selectionSettled,
      isFalse,
      reason: 'the selection is queued behind the removal commit',
    );
    expect(
      settings.defaultSkinId,
      'zeta',
      reason: 'the queued selection has not taken effect yet',
    );
    releaseRemoval.complete();
    await removal;
    final error = await selection;

    expect(error, isA<Exception>());
    expect(settings.defaultSkinId, 'alpha');
    expect(storage.getSkin('zeta'), isNull);
    expect(storage.defaultSkin?.id, 'alpha');
    final reloadedSettings = await newSettings(service);
    expect(reloadedSettings.defaultSkinId, 'alpha');
  });

  test('a failed selection persistence rolls back removal files, provenance '
      'and selection', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    _installSkin(root, 'zeta', version: '1.0.0', html: 'zeta-1');
    _writeMetadataFile(root, {
      'zeta': {
        ..._metadata('zeta', 'https://example.com/zeta.zip'),
        'installedVersion': '1.0.0',
        'etag': 'zeta-1',
      },
    });
    final service = _FailingDefaultSkinService();
    final settings = await newSettings(service);
    await settings.setDefaultSkinId('zeta');
    final storage = await openStorage(settings: settings);
    service.failNextDefaultSkinWrite = true;

    await expectLater(
      storage.removeSkin('zeta'),
      throwsA(isA<FileSystemException>()),
    );

    expect(settings.defaultSkinId, 'zeta');
    expect(storage.getSkin('zeta')?.version, '1.0.0');
    expect(
      File('${root.path}/zeta/index.html').readAsStringSync(),
      '<html>zeta-1</html>',
    );
    expect(_readMetadataFile(root)['zeta']['etag'], 'zeta-1');
    expect(_stagingEntries(root), isEmpty);
    final reloaded = await openStorage(
      settings: await newSettings(service),
      storage: _TransactionStorage(settings, webUIDir: root),
    );
    expect(reloaded.getSkin('zeta')?.version, '1.0.0');
    expect(reloaded.defaultSkin?.id, 'zeta');
  });

  Future<SettingsController> seedSelectedAlpha({
    bool withBeta = false,
    MockSettingsService? service,
  }) async {
    _installSkin(root, 'alpha', version: '1.0.0', html: 'alpha-1');
    if (withBeta) {
      _installSkin(root, 'beta', version: '1.0.0', html: 'beta-1');
    }
    _writeMetadataFile(root, {
      'alpha': {
        ..._metadata('alpha', _url),
        'installedVersion': '1.0.0',
        'etag': 'etag-1',
      },
      if (withBeta)
        'beta': {
          ..._metadata('beta', 'https://example.com/beta.zip'),
          'installedVersion': '1.0.0',
          'etag': 'beta-1',
        },
    });
    final settings = await newSettings(service);
    await settings.setDefaultSkinId('alpha');
    return settings;
  }

  void expectAlphaOriginal(WebUIStorage storage, SettingsController settings) {
    expect(storage.getSkin('alpha')?.version, '1.0.0');
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    final metadata = _readMetadataFile(root);
    expect(metadata['alpha']['etag'], 'etag-1');
    expect(metadata['alpha']['installedVersion'], '1.0.0');
    expect(metadata['alpha']['sourceUrl'], _url);
    expect(settings.defaultSkinId, 'alpha');
    expect(storage.defaultSkin?.id, 'alpha');
    expect(_stagingEntries(root), isEmpty);
  }

  test('a pending installation recovery blocks another install from '
      'replacing or clearing the journal and restores the original on '
      'reopen', () async {
    final settings = await seedSelectedAlpha();
    final storage = _InterruptedRestoreStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    storage
      ..failAfterCandidateMove = true
      ..failPreviousRestore = true;

    await expectLater(
      updateAlpha(storage),
      throwsA(isA<FileSystemException>()),
    );

    final pendingJournal = File('${root.path}/$_stagingDirName/$_journalName');
    expect(pendingJournal.existsSync(), isTrue);
    final journalBefore = pendingJournal.readAsStringSync();
    expect(
      _stagingEntries(root).where((name) => name.startsWith('previous_')),
      hasLength(1),
    );
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);

    final betaUrl = 'https://example.com/beta.zip';
    final betaError = await _capture(
      () => _installRemoteSkin(storage, 'beta', betaUrl, etag: 'beta-1'),
    );

    expect(betaError, isA<FileSystemException>());
    expect(pendingJournal.readAsStringSync(), journalBefore);
    final pendingEntries = _stagingEntries(root);
    expect(pendingEntries, hasLength(2));
    expect(pendingEntries, contains(_journalName));
    expect(
      pendingEntries.where((name) => name.startsWith('previous_')),
      hasLength(1),
    );
    expect(storage.getSkin('beta'), isNull);
    final metadataDuring = _readMetadataFile(root);
    expect(metadataDuring['alpha']['etag'], 'etag-1');
    expect(metadataDuring['beta'], isNull);

    final recovered = await openStorage(
      storage: _TransactionStorage(settings, webUIDir: root),
    );
    expectAlphaOriginal(recovered, settings);
    expect(_readMetadataFile(root)['beta'], isNull);

    await _installRemoteSkin(recovered, 'beta', betaUrl, etag: 'beta-1');
    final beta = recovered.installedSkins.singleWhere(
      (skin) => skin.manifestId == 'beta',
    );
    expect(recovered.getSkin(beta.id)?.version, '1.0.0');
    expect(_readMetadataFile(root)[beta.id]['sourceUrl'], betaUrl);
    expect(_readMetadataFile(root)[beta.id]['etag'], 'beta-1');
    expect(_stagingEntries(root), isEmpty);
  });

  test('a pending removal recovery blocks another removal from replacing '
      'or clearing the journal and restores the original on reopen', () async {
    final service = _FailingDefaultSkinService();
    final settings = await seedSelectedAlpha(withBeta: true, service: service);
    final storage = _InterruptedRestoreStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    storage.failRemovedRestore = true;
    service.failNextDefaultSkinWrite = true;

    await expectLater(
      storage.removeSkin('alpha'),
      throwsA(isA<FileSystemException>()),
    );

    final pendingJournal = File('${root.path}/$_stagingDirName/$_journalName');
    expect(pendingJournal.existsSync(), isTrue);
    final journalBefore = pendingJournal.readAsStringSync();
    expect(
      _stagingEntries(root).where((name) => name.startsWith('removed_')),
      hasLength(1),
    );
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);

    final betaRemovalError = await _capture(() => storage.removeSkin('beta'));

    expect(betaRemovalError, isA<FileSystemException>());
    expect(pendingJournal.readAsStringSync(), journalBefore);
    final pendingEntries = _stagingEntries(root);
    expect(pendingEntries, hasLength(2));
    expect(pendingEntries, contains(_journalName));
    expect(
      pendingEntries.where((name) => name.startsWith('removed_')),
      hasLength(1),
    );
    expect(storage.getSkin('beta')?.version, '1.0.0');
    expect(
      File('${root.path}/beta/index.html').readAsStringSync(),
      '<html>beta-1</html>',
    );
    final metadataDuring = _readMetadataFile(root);
    expect(metadataDuring['alpha']['etag'], 'etag-1');
    expect(metadataDuring['beta']['etag'], 'beta-1');
    expect(metadataDuring.containsKey('beta'), isTrue);
    expect(settings.defaultSkinId, 'alpha');

    final recovered = await openStorage(
      storage: _TransactionStorage(settings, webUIDir: root),
    );
    expectAlphaOriginal(recovered, settings);
    final recoveredMetadata = _readMetadataFile(root);
    expect(recoveredMetadata['beta']['etag'], 'beta-1');
    expect(
      recoveredMetadata['beta']['sourceUrl'],
      'https://example.com/beta.zip',
    );
    expect(recovered.getSkin('beta')?.version, '1.0.0');
    expect(
      File('${root.path}/beta/index.html').readAsStringSync(),
      '<html>beta-1</html>',
    );

    await recovered.removeSkin('alpha');
    expect(recovered.getSkin('alpha'), isNull);
    expect(settings.defaultSkinId, 'beta');
    expect(recovered.defaultSkin?.id, 'beta');
    expect(recovered.getSkin('beta')?.version, '1.0.0');
    expect(_readMetadataFile(root).containsKey('alpha'), isFalse);
    expect(_readMetadataFile(root)['beta']['etag'], 'beta-1');
    expect(_stagingEntries(root), isEmpty);
  });

  test('an explicit selection rejects while a pending removal recovery '
      'awaits and persists after recovery', () async {
    final service = _FailingDefaultSkinService();
    final settings = await seedSelectedAlpha(withBeta: true, service: service);
    final storage = _InterruptedRestoreStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    storage.failRemovedRestore = true;
    service.failNextDefaultSkinWrite = true;

    await expectLater(
      storage.removeSkin('alpha'),
      throwsA(isA<FileSystemException>()),
    );

    final pendingJournal = File('${root.path}/$_stagingDirName/$_journalName');
    expect(pendingJournal.existsSync(), isTrue);
    final journalBefore = pendingJournal.readAsStringSync();
    expect(
      _stagingEntries(root).where((name) => name.startsWith('removed_')),
      hasLength(1),
    );
    expect(Directory('${root.path}/alpha').existsSync(), isFalse);
    expect(await service.persistedDefaultSkinId(), 'alpha');

    final betaSelectionError = await _capture(
      () => storage.setDefaultSkin('beta'),
    );

    expect(betaSelectionError, isA<FileSystemException>());
    expect(settings.defaultSkinId, 'alpha');
    expect(await service.persistedDefaultSkinId(), 'alpha');
    expect(pendingJournal.readAsStringSync(), journalBefore);
    final pendingEntries = _stagingEntries(root);
    expect(pendingEntries, hasLength(2));
    expect(pendingEntries, contains(_journalName));
    expect(
      pendingEntries.where((name) => name.startsWith('removed_')),
      hasLength(1),
    );
    final metadataDuring = _readMetadataFile(root);
    expect(metadataDuring['alpha']['etag'], 'etag-1');
    expect(metadataDuring['alpha']['sourceUrl'], _url);
    expect(metadataDuring['beta']['etag'], 'beta-1');

    final recovered = await openStorage(
      storage: _TransactionStorage(settings, webUIDir: root),
    );
    expectAlphaOriginal(recovered, settings);
    expect(
      File('${root.path}/beta/index.html').readAsStringSync(),
      '<html>beta-1</html>',
    );
    expect(recovered.getSkin('beta')?.version, '1.0.0');

    await recovered.setDefaultSkin('beta');

    expect(settings.defaultSkinId, 'beta');
    expect(await service.persistedDefaultSkinId(), 'beta');
    final reloadedSettings = await newSettings(service);
    expect(reloadedSettings.defaultSkinId, 'beta');
    final reopened = await openStorage(settings: reloadedSettings);
    expect(reopened.defaultSkin?.id, 'beta');
    expect(reopened.getSkin('alpha')?.version, '1.0.0');
    expect(_readMetadataFile(root)['alpha']['etag'], 'etag-1');
    expect(_stagingEntries(root), isEmpty);
  });

  test('a failed rollback keeps its journal and restores the previous copy '
      'after restart', () async {
    _installSkin(root, 'alpha', version: '1.0.0', html: 'alpha-1');
    _writeMetadataFile(root, {
      'alpha': {
        ..._metadata('alpha', _url),
        'installedVersion': '1.0.0',
        'etag': 'etag-1',
      },
    });
    final settings = await newSettings();
    await settings.setDefaultSkinId('alpha');
    final storage = _InterruptedRestoreStorage(settings, webUIDir: root);
    await storage.initialize(downloadRemote: false);
    storage
      ..failAfterCandidateMove = true
      ..failPreviousRestore = true;

    await expectLater(
      updateAlpha(storage),
      throwsA(isA<FileSystemException>()),
    );

    expect(Directory('${root.path}/alpha').existsSync(), isFalse);
    final entries = _stagingEntries(root);
    expect(entries.where((name) => name.startsWith('previous_')), hasLength(1));
    expect(entries, contains(_journalName));

    final recovered = await openStorage(
      storage: _TransactionStorage(settings, webUIDir: root),
    );
    expect(recovered.getSkin('alpha')?.version, '1.0.0');
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    expect(_readMetadataFile(root)['alpha']['etag'], 'etag-1');
    expect(settings.defaultSkinId, 'alpha');
    expect(_stagingEntries(root), isEmpty);
  });

  test(
    'an interrupted previous-only rollback is retried across restarts',
    () async {
      final staging = Directory('${root.path}/$_stagingDirName')
        ..createSync(recursive: true);
      final previous = Directory('${staging.path}/previous_old');
      _installSkin(
        previous.parent,
        'alpha',
        directory: 'previous_old',
        version: '1.0.0',
        html: 'alpha-1',
      );
      final metadataBefore = const JsonEncoder.withIndent('  ').convert({
        'alpha': {
          ..._metadata('alpha', _url),
          'installedVersion': '1.0.0',
          'etag': 'etag-1',
        },
      });
      _writeMetadataFile(root, {
        'alpha': {
          ..._metadata('alpha', _url),
          'installedVersion': '2.0.0',
          'etag': 'etag-2',
        },
      });
      final settings = await newSettings();
      await settings.setDefaultSkinId('beta');
      _writeJournal(
        root,
        _journal(
          operation: 'install',
          skinId: 'alpha',
          committed: false,
          selectionBefore: 'alpha',
          candidateName: 'candidate_missing',
          previousName: 'previous_old',
          hadDestination: true,
          candidateDigest: '0' * 64,
          metadataFiles: {
            _metadataFileName: metadataBefore,
            _remoteBundledRegistryName: null,
            _assetRegistryName: null,
            _detachedRecoveryName: null,
          },
        ),
      );

      final failing = _InterruptedRestoreStorage(settings, webUIDir: root);
      await expectLater(
        failing.initialize(downloadRemote: false),
        throwsA(isA<FileSystemException>()),
      );
      expect(_stagingEntries(root), contains(_journalName));
      expect(File('${previous.path}/index.html').existsSync(), isTrue);

      final recovered = await openStorage(
        storage: _TransactionStorage(settings, webUIDir: root),
      );
      expect(recovered.getSkin('alpha')?.version, '1.0.0');
      expect(
        File('${root.path}/alpha/index.html').readAsStringSync(),
        '<html>alpha-1</html>',
      );
      expect(_readMetadataFile(root)['alpha']['etag'], 'etag-1');
      expect(settings.defaultSkinId, 'alpha');
      expect(_stagingEntries(root), isEmpty);
    },
  );

  test('an interrupted removal journal restores files, provenance, '
      'publication marker and selection before scanning', () async {
    _installSkin(root, 'alpha', version: '1.0.0', html: 'alpha-1');
    _installSkin(root, 'beta', version: '1.0.0');
    final metadataBefore = const JsonEncoder.withIndent('  ').convert({
      'alpha': {
        ..._metadata('alpha', _url),
        'installedVersion': '1.0.0',
        'etag': 'etag-1',
      },
    });
    File('${root.path}/$_metadataFileName').writeAsStringSync(metadataBefore);
    File('${root.path}/alpha/.rea_installation_id')
        .writeAsStringSync('marker-alpha');
    final staging = Directory('${root.path}/$_stagingDirName')
      ..createSync(recursive: true);
    Directory('${root.path}/alpha').renameSync('${staging.path}/removed_rem1');
    File('${staging.path}/removed_rem1/.rea_installation_id').deleteSync();
    File('${root.path}/$_metadataFileName').writeAsStringSync('{}');
    final settings = await newSettings();
    await settings.setDefaultSkinId('alpha');
    await settings.setDefaultSkinId('beta');
    _writeJournal(
      root,
      _journal(
        operation: 'remove',
        skinId: 'alpha',
        committed: false,
        selectionBefore: 'alpha',
        removedName: 'removed_rem1',
        hadDestination: true,
        metadataFiles: {
          _metadataFileName: metadataBefore,
          _remoteBundledRegistryName: null,
          _assetRegistryName: null,
          _detachedRecoveryName: null,
        },
        publicationMarker: {
          'state': 'file',
          'bytesBase64': base64Encode(utf8.encode('marker-alpha')),
        },
      ),
    );

    final storage = await openStorage(settings: settings);

    expect(storage.getSkin('alpha')?.version, '1.0.0');
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-1</html>',
    );
    expect(
      File('${root.path}/alpha/.rea_installation_id').readAsStringSync(),
      'marker-alpha',
    );
    expect(_readMetadataFile(root)['alpha']['etag'], 'etag-1');
    expect(settings.defaultSkinId, 'alpha');
    expect(storage.defaultSkin?.id, 'alpha');
    expect(_stagingEntries(root), isEmpty);
  });

  test('a committed removal journal finalizes cleanup idempotently', () async {
    _installSkin(root, 'beta', version: '1.0.0');
    final staging = Directory('${root.path}/$_stagingDirName')
      ..createSync(recursive: true);
    Directory('${staging.path}/removed_rem2').createSync(recursive: true);
    File('${staging.path}/removed_rem2/index.html')
        .writeAsStringSync('<html>alpha</html>');
    final settings = await newSettings();
    await settings.setDefaultSkinId('beta');
    _writeJournal(
      root,
      _journal(
        operation: 'remove',
        skinId: 'alpha',
        committed: true,
        selectionBefore: 'alpha',
        removedName: 'removed_rem2',
        hadDestination: true,
        publicationMarker: const {'state': 'absent'},
      ),
    );

    final storage = await openStorage(settings: settings);

    expect(storage.getSkin('alpha'), isNull);
    expect(storage.getSkin('beta')?.version, '1.0.0');
    expect(storage.defaultSkin?.id, 'beta');
    expect(_stagingEntries(root), isEmpty);
    final reopened = await openStorage(settings: settings);
    expect(reopened.installedSkins.map((skin) => skin.id), ['beta']);
    expect(_stagingEntries(root), isEmpty);
  });

  test('a committed install journal keeps the new generation and discards '
      'the previous backup', () async {
    _installSkin(root, 'alpha', version: '2.0.0', html: 'alpha-2');
    final previous = Directory('${root.path}/$_stagingDirName/previous_old');
    _installSkin(
      previous.parent,
      'alpha',
      directory: 'previous_old',
      version: '1.0.0',
    );
    final settings = await newSettings();
    await settings.setDefaultSkinId('alpha');
    _writeJournal(
      root,
      _journal(
        operation: 'install',
        skinId: 'alpha',
        committed: true,
        selectionBefore: 'alpha',
        candidateName: 'candidate_old',
        previousName: 'previous_old',
        hadDestination: true,
        candidateDigest: '0' * 64,
      ),
    );

    final storage = await openStorage(settings: settings);

    expect(storage.getSkin('alpha')?.version, '2.0.0');
    expect(
      File('${root.path}/alpha/index.html').readAsStringSync(),
      '<html>alpha-2</html>',
    );
    expect(_stagingEntries(root), isEmpty);
  });

  test('an unsafe journal is rejected without touching paths outside the '
      'webui directory', () async {
    _installSkin(root, 'alpha', version: '1.0.0');
    final outside = Directory('${tmpRoot.path}/escape')..createSync();
    File('${outside.path}/index.html')
        .writeAsStringSync('<html>outside</html>');
    final settings = await newSettings();
    _writeJournal(
      root,
      _journal(
        operation: 'install',
        skinId: '../escape',
        committed: false,
        selectionBefore: 'alpha',
        candidateName: '../../escape',
        hadDestination: true,
        candidateDigest: '0' * 64,
      ),
    );

    await expectLater(
      openStorage(settings: settings),
      throwsA(isA<FormatException>()),
    );
    expect(
      File('${outside.path}/index.html').existsSync(),
      isTrue,
      reason: 'journal paths must never reach outside the webui directory',
    );
    expect(Directory('${root.path}/alpha').existsSync(), isTrue);
    expect(outside.listSync(), hasLength(1));
  });

  test('an install after a failed registry load cannot publish ownership '
      'metadata', () async {
    _installSkin(root, 'beta', version: '1.0.0', html: 'beta-local');
    _writeMetadataFile(root, {
      'beta': {
        ..._metadata('beta', 'github_branch:acme/fork-skin@dist'),
        'manifestId': 'beta',
        'etag': 'fork-etag',
        'installedVersion': '1.0.0',
      },
    });
    final metadataFile = File('${root.path}/$_metadataFileName');
    final metadataBefore = metadataFile.readAsStringSync();
    File('${root.path}/$_remoteBundledRegistryName')
        .writeAsStringSync('{"truncated":');
    final settings = await newSettings();
    await settings.setDefaultSkinId('beta');
    final storage = WebUIStorage(settings, webUIDir: root);

    await expectLater(
      storage.initialize(downloadRemote: false),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      _installRemoteSkin(storage, 'alpha', _url),
      throwsA(isA<StateError>()),
    );

    expect(metadataFile.readAsStringSync(), metadataBefore);
    expect(settings.defaultSkinId, 'beta');
    expect(Directory('${root.path}/beta').existsSync(), isTrue);
    expect(
      root.listSync().whereType<Directory>().map((d) => p.basename(d.path)),
      ['beta'],
    );
    expect(_stagingEntries(root), isEmpty);
  });
}
