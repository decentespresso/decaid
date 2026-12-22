import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/skin_selector/skin_selector_page.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/mock_settings_service.dart';

class _RecordingWebUIStorage extends WebUIStorage {
  _RecordingWebUIStorage(super.settings, {super.webUIDir});

  Future<SkinInstallResult>? _activeInstall;

  Future<SkinInstallResult> get activeInstall {
    final install = _activeInstall;
    if (install == null) {
      throw StateError('No installation has started');
    }
    return install;
  }

  Future<SkinInstallResult> _record(Future<SkinInstallResult> install) {
    _activeInstall = install;
    return install;
  }

  @override
  Future<SkinInstallResult> installFromGitHubRelease(
    String repo, {
    String? assetName,
    bool includePrerelease = false,
    String? adoptInstallationId,
    bool installAsNewCopy = false,
  }) => _record(
    super.installFromGitHubRelease(
      repo,
      assetName: assetName,
      includePrerelease: includePrerelease,
      adoptInstallationId: adoptInstallationId,
      installAsNewCopy: installAsNewCopy,
    ),
  );

  @override
  Future<SkinInstallResult> installFromGitHub(
    String repo, {
    String branch = 'main',
    String? adoptInstallationId,
    bool installAsNewCopy = false,
  }) => _record(
    super.installFromGitHub(
      repo,
      branch: branch,
      adoptInstallationId: adoptInstallationId,
      installAsNewCopy: installAsNewCopy,
    ),
  );
}

class _ZipPicker extends FilePickerPlatform {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async => FilePickerResult([
    PlatformFile(name: 'skin.zip', size: 0, path: '/private/skin.zip'),
  ]);
}

class _DirectoryPicker extends FilePickerPlatform {
  _DirectoryPicker(this.selected);

  final String? selected;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async => selected;
}

class _FakeWebUIService extends Fake implements WebUIService {
  _FakeWebUIService({this.serving = false});

  bool serving;
  final List<String> servedPaths = [];

  @override
  bool get isServing => serving;

  @override
  Future<void> serveFolderAtPath(String path, {int port = 3000}) async {
    servedPaths.add(path);
    serving = true;
  }

  @override
  Future<void> stopServing() async {
    serving = false;
  }
}

WebUISkin _defaultBundledSkin() => WebUISkin(
  id: 'streamline.js',
  name: 'Streamline',
  path: '/tmp/streamline.js',
  version: '0.2.2',
  isBundled: true,
);

WebUIReaMetadata _sourceMetadata({
  required String skinId,
  String? manifestId,
  required String sourceUrl,
}) => WebUIReaMetadata(
  skinId: skinId,
  manifestId: manifestId ?? skinId,
  sourceUrl: sourceUrl,
  installedAt: DateTime.utc(2026, 1, 1),
);

class _FakeWebUIStorage extends Fake implements WebUIStorage {
  @override
  final ValueNotifier<Future<void>?> updateCheck = ValueNotifier(null);

  _FakeWebUIStorage({
    WebUISkin? skin,
    List<WebUISkin>? skins,
    String? defaultSkinId,
  }) : _skins = skins ?? [skin ?? _defaultBundledSkin()] {
    _defaultSkinId = defaultSkinId ?? (_skins.isEmpty ? null : _skins.first.id);
  }

  final List<WebUISkin> _skins;
  String? _defaultSkinId;

  String? releaseRepo;
  String? releaseAsset;
  String? branchRepo;
  String? branchName;
  String? releaseAdoptInstallationId;
  String? branchAdoptInstallationId;
  String? pathInstallResultId;
  bool pathInstallAddsSkin = false;
  Object? installError;
  Object? setDefaultSkinError;
  int installCalls = 0;
  Completer<void>? installGate;
  final List<String> defaultSkinSet = [];
  final List<String> removedSkinIds = [];

  @override
  List<WebUISkin> get installedSkins => List.unmodifiable(_skins);

  @override
  WebUISkin? get defaultSkin {
    final preferredId = _defaultSkinId;
    if (preferredId != null) {
      final preferred = getSkin(preferredId);
      if (preferred != null) return preferred;
    }
    final streamline = getSkin('streamline.js');
    if (streamline != null) return streamline;
    final bundled = _skins.where((skin) => skin.isBundled).firstOrNull;
    if (bundled != null) return bundled;
    return _skins.firstOrNull;
  }

  @override
  WebUISkin? getSkin(String id) =>
      _skins.where((skin) => skin.id == id).firstOrNull;

  @override
  Future<void> setDefaultSkin(String skinId) async {
    if (getSkin(skinId) == null) {
      throw Exception('Skin not found: $skinId');
    }
    if (setDefaultSkinError != null) throw setDefaultSkinError!;
    _defaultSkinId = skinId;
    defaultSkinSet.add(skinId);
  }

  @override
  Future<void> removeSkin(String skinId) async {
    final index = _skins.indexWhere((skin) => skin.id == skinId);
    if (index < 0) throw Exception('Skin not found: $skinId');
    if (_skins[index].isBundled) {
      throw Exception('Cannot remove bundled skin: $skinId');
    }
    _skins.removeAt(index);
    removedSkinIds.add(skinId);
    if (_defaultSkinId == skinId) {
      final fallback = _deterministicFallback(skinId);
      if (fallback != null) {
        _defaultSkinId = fallback.id;
        defaultSkinSet.add(fallback.id);
      } else {
        _defaultSkinId = null;
      }
    }
  }

  WebUISkin? _deterministicFallback(String removedSkinId) {
    final candidates = _skins
        .where((skin) => skin.id != removedSkinId)
        .toList();
    if (candidates.isEmpty) return null;
    int rank(WebUISkin skin) {
      if (skin.id == 'streamline.js') return 0;
      if (skin.isBundled) return 1;
      return 2;
    }

    candidates.sort((left, right) {
      final byRank = rank(left).compareTo(rank(right));
      if (byRank != 0) return byRank;
      return left.id.compareTo(right.id);
    });
    return candidates.first;
  }

  @override
  Future<String> installFromPath(
    String path, {
    bool overwriteIfExists = true,
  }) async {
    if (installError != null) throw installError!;
    final id = pathInstallResultId ?? _skins.first.id;
    if (pathInstallAddsSkin && getSkin(id) == null) {
      _skins.add(
        WebUISkin(
          id: id,
          name: 'Local Copy',
          path: '/tmp/$id',
          version: '1.0.0',
          isBundled: false,
        ),
      );
    }
    return id;
  }

  @override
  Future<SkinInstallResult> installFromGitHubRelease(
    String repo, {
    String? assetName,
    bool includePrerelease = false,
    String? adoptInstallationId,
    bool installAsNewCopy = false,
  }) async {
    installCalls++;
    await installGate?.future;
    if (installError != null) throw installError!;
    releaseRepo = repo;
    releaseAsset = assetName;
    releaseAdoptInstallationId = adoptInstallationId;
    if (adoptInstallationId != null) {
      final target = getSkin(adoptInstallationId);
      if (target == null) {
        throw Exception('Skin not found: $adoptInstallationId');
      }
      return SkinInstallResult(id: target.id, manifestId: target.manifestId);
    }
    _skins.add(
      WebUISkin(
        id: 'custom-skin',
        name: 'Custom Skin',
        path: '/tmp/custom-skin',
        version: '1.0.0',
        isBundled: false,
      ),
    );
    return const SkinInstallResult(
      id: 'custom-skin',
      manifestId: 'custom-skin',
    );
  }

  @override
  Future<SkinInstallResult> installFromGitHub(
    String repo, {
    String branch = 'main',
    String? adoptInstallationId,
    bool installAsNewCopy = false,
  }) async {
    installCalls++;
    await installGate?.future;
    if (installError != null) throw installError!;
    branchRepo = repo;
    branchName = branch;
    branchAdoptInstallationId = adoptInstallationId;
    if (adoptInstallationId != null) {
      final target = getSkin(adoptInstallationId);
      if (target == null) {
        throw Exception('Skin not found: $adoptInstallationId');
      }
      return SkinInstallResult(id: target.id, manifestId: target.manifestId);
    }
    _skins.add(
      WebUISkin(
        id: 'custom-skin',
        name: 'Custom Skin',
        path: '/tmp/custom-skin',
        version: '1.0.0',
        isBundled: false,
      ),
    );
    return const SkinInstallResult(
      id: 'custom-skin',
      manifestId: 'custom-skin',
    );
  }
}

const _realSourcesAsset = 'skin_sources.json';
const _realBundledManifestAsset = 'assets/bundled_skins/manifest.json';

class _RealStorageSelectorFixture {
  _RealStorageSelectorFixture({
    required this.tmpRoot,
    required this.root,
    required this.settings,
    required this.storage,
  });

  final Directory tmpRoot;
  final Directory root;
  final SettingsController settings;
  final _RecordingWebUIStorage storage;

  void dispose() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    rootBundle.evict(_realSourcesAsset);
    rootBundle.evict(_realBundledManifestAsset);
    if (tmpRoot.existsSync()) tmpRoot.deleteSync(recursive: true);
  }
}

Uint8List _releaseZipBytes({
  required String id,
  required String version,
  required String html,
}) {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        '$id/skin-manifest.json',
        jsonEncode({'id': id, 'name': id, 'version': version}),
      ),
    )
    ..addFile(ArchiveFile.string('$id/index.html', '<html>$html</html>'));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

MockClient _novaReleaseClient() => MockClient((request) async {
  final url = request.url.toString();
  if (url == 'https://api.github.com/repos/acme/nova-skin/releases/latest') {
    return http.Response(
      jsonEncode({
        'tag_name': 'v3.0.0',
        'name': 'Nova v3.0.0',
        'published_at': '2026-02-01T00:00:00Z',
        'assets': [
          {
            'name': 'skin.zip',
            'browser_download_url':
                'https://github.com/acme/nova-skin/releases/download/'
                'v3.0.0/skin.zip',
            'size': 1234,
          },
        ],
      }),
      200,
    );
  }
  if (url ==
      'https://github.com/acme/nova-skin/releases/download/v3.0.0/skin.zip') {
    return http.Response.bytes(
      _releaseZipBytes(id: 'beta', version: '3.0.0', html: 'beta-remote'),
      200,
    );
  }
  return http.Response('not found: $url', 404);
});

Future<_RealStorageSelectorFixture> _openDetachedSelectorFixture() async {
  final tmpRoot = Directory.systemTemp.createTempSync('skin_selector_real');
  final tempRoot = Directory('${tmpRoot.path}/tmp')..createSync();
  final root = Directory('${tmpRoot.path}/web-ui')..createSync();
  rootBundle.evict(_realSourcesAsset);
  rootBundle.evict(_realBundledManifestAsset);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (message) async {
        final key = const StringCodec().decodeMessage(message);
        final Object? payload;
        switch (key) {
          case _realSourcesAsset:
            payload = const [
              {
                'type': 'github_release',
                'repo': 'acme/release-skin',
                'skinId': 'alpha',
              },
            ];
          case _realBundledManifestAsset:
            payload = const <Object>[];
          default:
            payload = null;
        }
        if (payload == null) return null;
        return ByteData.sublistView(
          Uint8List.fromList(utf8.encode(jsonEncode(payload))),
        );
      });
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => tempRoot.path,
      );

  final betaDir = Directory('${root.path}/beta')..createSync();
  File('${betaDir.path}/skin-manifest.json').writeAsStringSync(
    jsonEncode({'id': 'beta', 'name': 'beta', 'version': '0.2.2'}),
  );
  File('${betaDir.path}/index.html')
      .writeAsStringSync('<html>beta-local</html>');
  File('${root.path}/.rea_metadata.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'beta': {
        'skinId': 'beta',
        'manifestId': 'beta',
        'sourceUrl': 'github_release:acme/release-skin@nova-v0.2.2',
        'installedVersion': '0.2.2',
        'installedAt': '2026-01-01T00:00:00.000',
        'lastChecked': '2026-01-02T00:00:00.000',
      },
    }),
  );
  File('${root.path}/.remote_bundled_registry.json')
      .writeAsStringSync(jsonEncode(['beta']));
  final settings = SettingsController(MockSettingsService());
  await settings.loadSettings();
  await settings.setDefaultSkinId('beta');
  final storage = _RecordingWebUIStorage(settings, webUIDir: root);
  await storage.initialize(downloadRemote: false);
  return _RealStorageSelectorFixture(
    tmpRoot: tmpRoot,
    root: root,
    settings: settings,
    storage: storage,
  );
}

Future<void> _pumpRealStoragePage(
  WidgetTester tester,
  _RealStorageSelectorFixture fixture,
  _FakeWebUIService service,
) async {
  await tester.pumpWidget(
    ShadApp(
      home: ScaffoldMessenger(
        child: SkinSelectorPage(
          settingsController: fixture.settings,
          webUIService: service,
          webUIStorage: fixture.storage,
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  bool realAsync = false,
}) async {
  final maxPumps = realAsync ? 3000 : 300;
  for (var i = 0; i < maxPumps && !condition(); i++) {
    if (realAsync) {
      await Future<void>(() {});
    }
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}

Future<void> _pumpPage(
  WidgetTester tester,
  _FakeWebUIStorage storage, {
  _FakeWebUIService? service,
}) async {
  await tester.pumpWidget(
    ShadApp(
      home: ScaffoldMessenger(
        child: SkinSelectorPage(
          settingsController: SettingsController(MockSettingsService()),
          webUIService: service ?? _FakeWebUIService(),
          webUIStorage: storage,
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _openInstallMenu(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('Skin actions'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Install skin'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<_FakeWebUIStorage> _runAdoptionFlow(
  WidgetTester tester, {
  required String installMenuItem,
  required String repo,
  required String detail,
}) async {
  final storage = _FakeWebUIStorage(
    skins: [
      WebUISkin(
        id: 'alpha',
        manifestId: 'alpha',
        name: 'Alpha',
        path: '/tmp/alpha',
        version: '1.0.0',
        isBundled: true,
        reaMetadata: _sourceMetadata(
          skinId: 'alpha',
          sourceUrl: 'github_release:acme/release-skin@v1.0.0',
        ),
      ),
      WebUISkin(
        id: 'local-orphan',
        manifestId: 'alpha',
        name: 'Local Skin',
        path: '/tmp/local-orphan',
        version: '0.5.0',
        isBundled: false,
      ),
      WebUISkin(
        id: 'already-sourced',
        manifestId: 'beta',
        name: 'Sourced Skin',
        path: '/tmp/already-sourced',
        version: '1.0.0',
        isBundled: false,
        reaMetadata: _sourceMetadata(
          skinId: 'already-sourced',
          sourceUrl: 'github_branch:acme/sourced@main',
        ),
      ),
    ],
  );
  await _pumpPage(tester, storage);
  await _openInstallMenu(tester, installMenuItem);

  expect(find.text('Install as a new copy'), findsOneWidget);
  await tester.tap(find.text('Install as a new copy'));
  await tester.pumpAndSettle();
  expect(find.text('Adopt Local Skin (local-orphan)'), findsOneWidget);
  expect(find.textContaining('Sourced Skin'), findsNothing);
  expect(find.textContaining('Adopt Alpha'), findsNothing);
  await tester.tap(find.text('Adopt Local Skin (local-orphan)'));
  await tester.pumpAndSettle();

  await tester.enterText(find.byType(TextField).at(0), repo);
  if (detail.isNotEmpty) {
    await tester.enterText(find.byType(TextField).at(1), detail);
  }
  await tester.tap(find.text('Install'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));

  expect(storage.defaultSkinSet, isEmpty);
  expect(find.text('Skin installed from GitHub'), findsOneWidget);
  return storage;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('local skin ZIP failure hides filesystem diagnostics', (
    tester,
  ) async {
    final picker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _ZipPicker();
    addTearDown(() => FilePickerPlatform.instance = picker);
    final storage = _FakeWebUIStorage()
      ..installError = const FileSystemException(
        'private filesystem diagnostics',
        '/private/skin.zip',
      );
    await _pumpPage(tester, storage);

    await _openInstallMenu(tester, 'ZIP file');

    expect(
      find.text(
        "Couldn't install the skin. Check storage space and file permissions, then try again.",
      ),
      findsOneWidget,
    );
    expect(find.textContaining('private'), findsNothing);
    expect(find.textContaining('FileSystemException'), findsNothing);
  });

  testWidgets('the skin installation submenu fits a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pumpPage(tester, _FakeWebUIStorage());

    await tester.tap(find.byTooltip('Skin actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Install skin'));
    await tester.pumpAndSettle();
    expect(find.text('GitHub Release').hitTestable(), findsOneWidget);
    expect(find.text('ZIP file').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('skin actions group updates and all installation sources', (
    tester,
  ) async {
    await _pumpPage(tester, _FakeWebUIStorage());

    expect(find.text('Check for updates'), findsNothing);
    expect(find.byTooltip('Install skin'), findsNothing);
    final cogwheel = find.widgetWithIcon(IconButton, LucideIcons.settings);
    final button = tester.widget<IconButton>(cogwheel);
    expect(button.iconSize, 28);
    expect(
      button.color,
      ShadTheme.of(tester.element(cogwheel)).colorScheme.primary,
    );
    await tester.tap(find.byTooltip('Skin actions'));
    await tester.pumpAndSettle();
    expect(find.text('Check for updates'), findsOneWidget);
    expect(find.text('Install skin'), findsOneWidget);
    await tester.tap(find.text('Install skin'));
    await tester.pumpAndSettle();
    expect(find.text('GitHub Release'), findsOneWidget);
    expect(find.text('GitHub Branch'), findsOneWidget);
    expect(find.text('ZIP file'), findsOneWidget);
    expect(find.text('Advanced'), findsNothing);
  });

  testWidgets('long removable skin names fit the narrow dropdown', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const name = 'A very long custom skin name for a narrow display';
    final storage = _FakeWebUIStorage(
      skin: WebUISkin(
        id: 'long-custom-skin',
        name: name,
        path: '/tmp/long-custom-skin',
        version: '1.2.3',
        isBundled: false,
      ),
    );
    await _pumpPage(tester, storage);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove $name').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('install menu installs a skin from a GitHub release', (
    tester,
  ) async {
    final storage = _FakeWebUIStorage();
    await _pumpPage(tester, storage);

    await _openInstallMenu(tester, 'GitHub Release');

    await tester.enterText(find.byType(TextField).at(0), 'tadelv/passione');
    await tester.enterText(find.byType(TextField).at(1), 'passione.zip');
    await tester.tap(find.text('Install'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(storage.releaseRepo, 'tadelv/passione');
    expect(storage.releaseAsset, 'passione.zip');
    expect(storage.releaseAdoptInstallationId, isNull);
    expect(find.text('Skin installed from GitHub'), findsOneWidget);

    // the installed skin is visible after the selector rebuilds
    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    expect(find.text('Custom Skin'), findsOneWidget);
  });

  testWidgets('install menu installs a skin from a GitHub branch', (
    tester,
  ) async {
    final storage = _FakeWebUIStorage();
    await _pumpPage(tester, storage);

    await _openInstallMenu(tester, 'GitHub Branch');

    await tester.enterText(find.byType(TextField).at(0), 'tadelv/passione');
    await tester.enterText(find.byType(TextField).at(1), 'dev');
    await tester.tap(find.text('Install'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(storage.branchRepo, 'tadelv/passione');
    expect(storage.branchName, 'dev');
    expect(storage.branchAdoptInstallationId, isNull);
    expect(find.text('Skin installed from GitHub'), findsOneWidget);

    // the installed skin is visible after the selector rebuilds
    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    expect(find.text('Custom Skin'), findsOneWidget);
  });

  testWidgets('empty branch defaults to main', (tester) async {
    final storage = _FakeWebUIStorage();
    await _pumpPage(tester, storage);

    await _openInstallMenu(tester, 'GitHub Branch');

    await tester.enterText(find.byType(TextField).at(0), 'tadelv/passione');
    // explicitly clear the pre-filled branch field so the default path runs
    await tester.enterText(find.byType(TextField).at(1), '');
    await tester.tap(find.text('Install'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(storage.branchRepo, 'tadelv/passione');
    expect(storage.branchName, 'main');
  });

  testWidgets('install failure surfaces the storage error', (tester) async {
    final storage = _FakeWebUIStorage()
      ..installError = Exception('No .zip asset found in release');
    await _pumpPage(tester, storage);

    await _openInstallMenu(tester, 'GitHub Release');

    await tester.enterText(find.byType(TextField).at(0), 'acme/custom-skin');
    await tester.tap(find.text('Install'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining("Couldn't install the skin"), findsOneWidget);
  });

  testWidgets('a source identity conflict shows the distribution model', (
    tester,
  ) async {
    const message =
        'GitHub release repository "acme/release-skin" provides the installed '
        'skin "alpha", but the downloaded package declares a different skin '
        'id ("beta"). A GitHub release repository can provide one skin, and a '
        'GitHub branch one skin per branch. Remove the extra skin and install '
        'it again from its own repository or branch.';
    final storage = _FakeWebUIStorage()
      ..installError = const UserFacingFormatException(message);
    await _pumpPage(tester, storage);

    await _openInstallMenu(tester, 'GitHub Release');

    await tester.enterText(find.byType(TextField).at(0), 'acme/release-skin');
    await tester.tap(find.text('Install'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text("Couldn't install the skin. $message"), findsOneWidget);
  });

  testWidgets('offline install retries the same repository and asset', (
    tester,
  ) async {
    final storage = _FakeWebUIStorage()
      ..installError = const SocketException(
        'Failed host lookup: api.github.com',
      );
    await _pumpPage(tester, storage);
    await _openInstallMenu(tester, 'GitHub Release');
    await tester.enterText(find.byType(TextField).at(0), 'acme/custom-skin');
    await tester.enterText(find.byType(TextField).at(1), 'custom.zip');
    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        "Couldn't install the skin. Check your internet connection and try again.",
      ),
      findsOneWidget,
    );
    expect(find.textContaining('SocketException'), findsNothing);
    storage.installError = null;
    final gate = Completer<void>();
    storage.installGate = gate;
    final retry = tester
        .widget<SnackBarAction>(find.byType(SnackBarAction))
        .onPressed;
    await tester.tap(find.text('Retry'));
    retry();
    await tester.pump();
    expect(storage.installCalls, 2);
    gate.complete();
    await tester.pumpAndSettle();
    expect(storage.installCalls, 2);
    expect(storage.releaseRepo, 'acme/custom-skin');
    expect(storage.releaseAsset, 'custom.zip');
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Skin installed from GitHub'), findsOneWidget);
  });

  testWidgets(
    'installation completion after disposal does not update the page',
    (tester) async {
      final gate = Completer<void>();
      final storage = _FakeWebUIStorage()..installGate = gate;
      await _pumpPage(tester, storage);
      await _openInstallMenu(tester, 'GitHub Release');
      await tester.enterText(find.byType(TextField).at(0), 'acme/custom-skin');
      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      gate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'selector distinguishes same-name installations by source, status and id '
    'without showing URL secrets',
    (tester) async {
      final logs = <String>[];
      final subscription = Logger.root.onRecord.listen(
        (record) => logs.add('${record.message} ${record.error ?? ''}'),
      );
      addTearDown(subscription.cancel);
      final storage = _FakeWebUIStorage(
        skins: [
          WebUISkin(
            id: 'alpha',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha',
            version: '1.0.0',
            isBundled: true,
            reaMetadata: _sourceMetadata(
              skinId: 'alpha',
              sourceUrl: 'github_release:acme/release-skin@v1.0.0',
            ),
          ),
          WebUISkin(
            id: 'alpha-fork',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha-fork',
            version: '1.1.0',
            isBundled: false,
            reaMetadata: _sourceMetadata(
              skinId: 'alpha-fork',
              manifestId: 'alpha',
              sourceUrl: 'github_branch:acme/fork-skin@dist',
            ),
          ),
          WebUISkin(
            id: 'alpha-local',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha-local',
            version: '0.9.0',
            isBundled: false,
          ),
          WebUISkin(
            id: 'alpha-url',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha-url',
            version: '1.2.0',
            isBundled: false,
            reaMetadata: _sourceMetadata(
              skinId: 'alpha-url',
              manifestId: 'alpha',
              sourceUrl:
                  'https://user:supersecret@downloads.example.test/alpha.zip'
                  '?token=querysecret#fragment',
            ),
          ),
        ],
      );
      await _pumpPage(tester, storage);

      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pumpAndSettle();

      expect(
        find.textContaining(
          'GitHub release acme/release-skin · Bundled · alpha',
        ),
        findsWidgets,
      );
      expect(
        find.textContaining(
          'GitHub branch acme/fork-skin@dist · User-installed · alpha-fork',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Local · User-installed · alpha-local'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'https://downloads.example.test/alpha.zip · '
          'User-installed · alpha-url',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('supersecret'), findsNothing);
      expect(find.textContaining('querysecret'), findsNothing);
      expect(find.textContaining('token='), findsNothing);

      await tester.tap(
        find.textContaining('https://downloads.example.test/alpha.zip'),
      );
      await tester.pumpAndSettle();

      expect(
        logs.join('\n'),
        isNot(anyOf(contains('supersecret'), contains('querysecret'))),
      );
    },
  );

  testWidgets('installing a same-id fork does not automatically select it', (
    tester,
  ) async {
    final service = _FakeWebUIService();
    final storage = _FakeWebUIStorage();
    await _pumpPage(tester, storage, service: service);

    await _openInstallMenu(tester, 'GitHub Release');
    await tester.enterText(find.byType(TextField).at(0), 'acme/fork-skin');
    await tester.tap(find.text('Install'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(storage.getSkin('custom-skin'), isNotNull);
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byType(DropdownButton<String>).first,
          )
          .value,
      'streamline.js',
    );
    expect(storage.defaultSkinSet, isEmpty);
    expect(service.servedPaths, isEmpty);
  });

  testWidgets(
    'GitHub release install offers explicit adoption of an unprotected local '
    'installation',
    (tester) async {
      final storage = await _runAdoptionFlow(
        tester,
        installMenuItem: 'GitHub Release',
        repo: 'acme/adopt-skin',
        detail: '',
      );

      expect(storage.releaseRepo, 'acme/adopt-skin');
      expect(storage.releaseAdoptInstallationId, 'local-orphan');
      expect(storage.branchAdoptInstallationId, isNull);
    },
  );

  testWidgets(
    'GitHub branch install offers explicit adoption of an unprotected local '
    'installation',
    (tester) async {
      final storage = await _runAdoptionFlow(
        tester,
        installMenuItem: 'GitHub Branch',
        repo: 'acme/adopt-skin',
        detail: 'dist',
      );

      expect(storage.branchRepo, 'acme/adopt-skin');
      expect(storage.branchName, 'dist');
      expect(storage.branchAdoptInstallationId, 'local-orphan');
      expect(storage.releaseAdoptInstallationId, isNull);
    },
  );

  testWidgets('installing a local ZIP copy does not automatically select it', (
    tester,
  ) async {
    final picker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _ZipPicker();
    addTearDown(() => FilePickerPlatform.instance = picker);
    final service = _FakeWebUIService();
    final storage = _FakeWebUIStorage()
      ..pathInstallResultId = 'local-copy'
      ..pathInstallAddsSkin = true;
    await _pumpPage(tester, storage, service: service);

    await _openInstallMenu(tester, 'ZIP file');

    expect(storage.getSkin('local-copy'), isNotNull);
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byType(DropdownButton<String>).first,
          )
          .value,
      'streamline.js',
    );
    expect(storage.defaultSkinSet, isEmpty);
    expect(service.servedPaths, isEmpty);
    expect(find.text('Custom skin installed'), findsOneWidget);
  });

  testWidgets(
    'selecting a skin while stopped reports a safe failure and restores the '
    'saved default',
    (tester) async {
      final service = _FakeWebUIService();
      final storage =
          _FakeWebUIStorage(
              defaultSkinId: 'streamline.js',
              skins: [
                _defaultBundledSkin(),
                WebUISkin(
                  id: 'alpha',
                  manifestId: 'alpha',
                  name: 'Alpha',
                  path: '/tmp/alpha',
                  version: '1.0.0',
                  isBundled: false,
                ),
              ],
            )
            ..setDefaultSkinError = const FileSystemException(
              'private save diagnostics',
              '/private/preferences',
            );
      await _pumpPage(tester, storage, service: service);

      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha').last);
      await tester.pumpAndSettle();

      expect(service.servedPaths, isEmpty);
      expect(storage.defaultSkin!.id, 'streamline.js');
      expect(storage.defaultSkinSet, isEmpty);
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byType(DropdownButton<String>).first,
            )
            .value,
        'streamline.js',
      );
      expect(
        find.text(
          "Couldn't save the selected skin. Check storage space and file "
          'permissions, then try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('private save diagnostics'), findsNothing);
      expect(find.textContaining('FileSystemException'), findsNothing);
    },
  );

  testWidgets(
    'selecting a skin while serving reports the running skin and restores '
    'the saved default',
    (tester) async {
      final service = _FakeWebUIService(serving: true);
      final storage =
          _FakeWebUIStorage(
              defaultSkinId: 'streamline.js',
              skins: [
                _defaultBundledSkin(),
                WebUISkin(
                  id: 'alpha',
                  manifestId: 'alpha',
                  name: 'Alpha',
                  path: '/tmp/alpha',
                  version: '1.0.0',
                  isBundled: false,
                ),
              ],
            )
            ..setDefaultSkinError = const FileSystemException(
              'private save diagnostics',
              '/private/preferences',
            );
      await _pumpPage(tester, storage, service: service);

      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha').last);
      await tester.pumpAndSettle();

      expect(service.servedPaths, ['/tmp/alpha']);
      expect(service.isServing, isTrue);
      expect(storage.defaultSkin!.id, 'streamline.js');
      expect(storage.defaultSkinSet, isEmpty);
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byType(DropdownButton<String>).first,
            )
            .value,
        'streamline.js',
      );
      expect(
        find.text(
          'Skin server restarted with Alpha, but saving it as the default '
          'skin failed; Streamline is still the saved default',
        ),
        findsOneWidget,
      );
      expect(find.text('Skin server restarted with Alpha'), findsNothing);
      expect(find.textContaining('private save diagnostics'), findsNothing);
      expect(find.textContaining('FileSystemException'), findsNothing);
    },
  );

  testWidgets(
    'starting the server reports a safe failure when saving the default '
    'skin fails',
    (tester) async {
      final service = _FakeWebUIService();
      final storage =
          _FakeWebUIStorage(
              defaultSkinId: 'alpha',
              skins: [
                _defaultBundledSkin(),
                WebUISkin(
                  id: 'alpha',
                  manifestId: 'alpha',
                  name: 'Alpha',
                  path: '/tmp/alpha',
                  version: '1.0.0',
                  isBundled: false,
                ),
              ],
            )
            ..setDefaultSkinError = const FileSystemException(
              'private save diagnostics',
              '/private/preferences',
            );
      await _pumpPage(tester, storage, service: service);

      await tester.tap(find.text('Start server'));
      await tester.pumpAndSettle();

      expect(service.servedPaths, ['/tmp/alpha']);
      expect(service.isServing, isTrue);
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byType(DropdownButton<String>).first,
            )
            .value,
        'alpha',
      );
      expect(
        find.text(
          'Skin server started with Alpha, but saving it as the default skin '
          'failed; Alpha is still the saved default',
        ),
        findsOneWidget,
      );
      expect(find.text('Skin server started with Alpha'), findsNothing);
      expect(find.textContaining('private save diagnostics'), findsNothing);
      expect(find.textContaining('FileSystemException'), findsNothing);
    },
  );

  testWidgets(
    'removal confirmation shows the exact same-name installation detail '
    'and cancel is non-destructive',
    (tester) async {
      final service = _FakeWebUIService();
      final storage = _FakeWebUIStorage(
        defaultSkinId: 'alpha',
        skins: [
          WebUISkin(
            id: 'alpha',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha',
            version: '1.0.0',
            isBundled: true,
            reaMetadata: _sourceMetadata(
              skinId: 'alpha',
              sourceUrl: 'github_release:acme/release-skin@v1.0.0',
            ),
          ),
          WebUISkin(
            id: 'alpha-fork',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha-fork',
            version: '1.1.0',
            isBundled: false,
            reaMetadata: _sourceMetadata(
              skinId: 'alpha-fork',
              manifestId: 'alpha',
              sourceUrl: 'github_branch:acme/fork-skin@dist',
            ),
          ),
        ],
      );
      await _pumpPage(tester, storage, service: service);

      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove Alpha').hitTestable());
      await tester.pumpAndSettle();

      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(
          of: dialog,
          matching: find.text(
            'GitHub branch acme/fork-skin@dist · User-installed · alpha-fork',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('acme/release-skin'),
        ),
        findsNothing,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(storage.removedSkinIds, isEmpty);
      expect(storage.installedSkins.map((skin) => skin.id).toList(), [
        'alpha',
        'alpha-fork',
      ]);
      expect(storage.defaultSkin!.id, 'alpha');
      expect(storage.defaultSkinSet, isEmpty);
      expect(service.servedPaths, isEmpty);
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byType(DropdownButton<String>).first,
            )
            .value,
        'alpha',
      );
    },
  );

  testWidgets(
    'removing the selected fork serves and selects the persisted fallback',
    (tester) async {
      final service = _FakeWebUIService(serving: true);
      final storage = _FakeWebUIStorage(
        defaultSkinId: 'alpha-fork',
        skins: [
          WebUISkin(
            id: 'alpha',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha',
            version: '1.0.0',
            isBundled: true,
            reaMetadata: _sourceMetadata(
              skinId: 'alpha',
              sourceUrl: 'github_release:acme/release-skin@v1.0.0',
            ),
          ),
          WebUISkin(
            id: 'alpha-fork',
            manifestId: 'alpha',
            name: 'Alpha',
            path: '/tmp/alpha-fork',
            version: '1.1.0',
            isBundled: false,
            reaMetadata: _sourceMetadata(
              skinId: 'alpha-fork',
              manifestId: 'alpha',
              sourceUrl: 'github_branch:acme/fork-skin@dist',
            ),
          ),
        ],
      );
      await _pumpPage(tester, storage, service: service);

      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Remove Alpha').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Remove Alpha').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(storage.removedSkinIds, ['alpha-fork']);
      expect(storage.getSkin('alpha'), isNotNull);
      expect(storage.getSkin('alpha')!.isBundled, isTrue);
      expect(storage.defaultSkin!.id, 'alpha');
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byType(DropdownButton<String>).first,
            )
            .value,
        'alpha',
      );
      expect(service.servedPaths.last, '/tmp/alpha');
    },
  );

  testWidgets('installing as a new copy preserves a recovery-eligible detached '
      'installation and the original selection', (tester) async {
    final fixture = (await tester.runAsync(_openDetachedSelectorFixture))!;
    addTearDown(fixture.dispose);
    expect(fixture.storage.getSkin('beta')!.reaMetadata, isNull);
    expect(
      File('${fixture.root.path}/.detached_recovery.json').readAsStringSync(),
      contains('beta'),
    );
    final service = _FakeWebUIService();
    await tester.runAsync(() async {
      await http.runWithClient(() async {
        await _pumpRealStoragePage(tester, fixture, service);
        await tester.tap(find.byTooltip('Skin actions'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Install skin'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('GitHub Release'));
        await tester.pumpAndSettle();
        expect(find.text('Install as a new copy'), findsOneWidget);
        await tester.enterText(find.byType(TextField).at(0), 'acme/nova-skin');
        await tester.tap(find.text('Install'));
        await tester.pump();
        await fixture.storage.activeInstall;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }, _novaReleaseClient);
    });

    final preserved = fixture.storage.getSkin('beta')!;
    expect(preserved.reaMetadata, isNull);
    expect(
      File('${fixture.root.path}/beta/index.html').readAsStringSync(),
      '<html>beta-local</html>',
    );
    final copies = fixture.storage.installedSkins
        .where((skin) => skin.manifestId == 'beta')
        .toList();
    expect(copies, hasLength(2));
    final fork = copies.singleWhere((skin) => skin.id != 'beta');
    expect(fork.isBundled, isFalse);
    expect(fork.reaMetadata!.sourceUrl, 'github_release:acme/nova-skin@v3.0.0');
    expect(
      File('${fixture.root.path}/${fork.id}/index.html').readAsStringSync(),
      '<html>beta-remote</html>',
    );
    expect(fixture.settings.defaultSkinId, 'beta');
    expect(fixture.storage.defaultSkin?.id, 'beta');
    expect(service.servedPaths, isEmpty);
    expect(
      File('${fixture.root.path}/.detached_recovery.json').readAsStringSync(),
      contains('beta'),
    );
  });

  testWidgets(
    'explicit adoption from the selector retains the detached installation '
    'and selection',
    (tester) async {
      final fixture = (await tester.runAsync(_openDetachedSelectorFixture))!;
      addTearDown(fixture.dispose);
      final service = _FakeWebUIService();
      await tester.runAsync(() async {
        await http.runWithClient(() async {
          await _pumpRealStoragePage(tester, fixture, service);
          await tester.tap(find.byTooltip('Skin actions'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Install skin'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('GitHub Release'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Install as a new copy'));
          await tester.pumpAndSettle();
          expect(find.text('Adopt beta (beta)'), findsOneWidget);
          await tester.tap(find.text('Adopt beta (beta)'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byType(TextField).at(0),
            'acme/nova-skin',
          );
          await tester.tap(find.text('Install'));
          await tester.pump();
          await fixture.storage.activeInstall;
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }, _novaReleaseClient);
      });

      expect(fixture.storage.installedSkins.map((skin) => skin.id).toList(), [
        'beta',
      ]);
      expect(fixture.storage.getSkin('beta')!.version, '3.0.0');
      expect(
        fixture.storage.getSkin('beta')!.reaMetadata!.sourceUrl,
        'github_release:acme/nova-skin@v3.0.0',
      );
      expect(
        File('${fixture.root.path}/beta/index.html').readAsStringSync(),
        '<html>beta-remote</html>',
      );
      expect(
        File('${fixture.root.path}/.detached_recovery.json').existsSync(),
        isFalse,
      );
      expect(fixture.settings.defaultSkinId, 'beta');
      expect(service.servedPaths, isEmpty);
    },
  );

  testWidgets('removing an unrelated skin keeps a valid live-edit session', (
    tester,
  ) async {
    final liveDirectory = Directory.systemTemp.createTempSync('live_edit');
    addTearDown(() {
      if (liveDirectory.existsSync()) liveDirectory.deleteSync(recursive: true);
    });
    File('${liveDirectory.path}/index.html')
        .writeAsStringSync('<html>live</html>');
    final picker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _DirectoryPicker(liveDirectory.path);
    addTearDown(() => FilePickerPlatform.instance = picker);

    final service = _FakeWebUIService();
    final storage = _FakeWebUIStorage(
      defaultSkinId: 'streamline.js',
      skins: [
        _defaultBundledSkin(),
        WebUISkin(
          id: 'local-fork',
          manifestId: 'alpha',
          name: 'Alpha',
          path: '/tmp/local-fork',
          version: '1.0.0',
          isBundled: false,
        ),
      ],
    );
    await _pumpPage(tester, storage, service: service);

    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Live-edit from folder...').last);
      await _pumpUntil(
        tester,
        () => service.servedPaths.isNotEmpty,
        realAsync: true,
      );
      await tester.pump();
    });
    expect(service.servedPaths, [liveDirectory.path]);
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byType(DropdownButton<String>).first,
          )
          .value,
      '__live_edit__',
    );

    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove Alpha').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();

    expect(storage.removedSkinIds, ['local-fork']);
    expect(service.isServing, isTrue);
    expect(
      service.servedPaths,
      [liveDirectory.path],
      reason:
          'removing an unrelated skin must not restart the live-edit server',
    );
    expect(storage.defaultSkinSet, isEmpty);
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byType(DropdownButton<String>).first,
          )
          .value,
      '__live_edit__',
    );
  });
}
