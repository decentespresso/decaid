import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:reaprime/src/launcher/launcher_view.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/skin_feature/skin_view.dart';
import 'package:reaprime/src/skin_selector/skin_selector_page.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'helpers/mock_settings_service.dart';

const String _skinViewSentinel = 'SKIN VIEW SENTINEL';

final String _primaryActionLabel = Platform.isLinux
    ? 'Open in Browser'
    : 'Go to skin';

class _RecordingUrlLauncher extends Fake
    with MockPlatformInterfaceMixin
    implements UrlLauncherPlatform {
  final List<String> launched = [];

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(url);
    return true;
  }

  @override
  Future<bool> supportsMode(PreferredLaunchMode mode) async => true;

  @override
  Future<bool> supportsCloseForMode(PreferredLaunchMode mode) async => false;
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

class _FakeWebUIStorage extends Fake implements WebUIStorage {
  @override
  final ValueNotifier<Future<void>?> updateCheck = ValueNotifier(null);

  _FakeWebUIStorage({List<WebUISkin>? skins, String? defaultSkinId})
    : _skins = skins ?? [_defaultSkin()] {
    _defaultSkinId = defaultSkinId ?? (_skins.isEmpty ? null : _skins.first.id);
  }

  static WebUISkin _defaultSkin() => WebUISkin(
    id: 'streamline.js',
    name: 'Streamline',
    path: '/tmp/streamline.js',
    version: '0.2.2',
    isBundled: true,
  );

  final List<WebUISkin> _skins;
  String? _defaultSkinId;

  String? defaultSkinSet;
  final List<String> defaultSkinSets = [];

  @override
  List<WebUISkin> get installedSkins => List.unmodifiable(_skins);

  @override
  WebUISkin? get defaultSkin {
    final preferredId = _defaultSkinId;
    if (preferredId != null) {
      final preferred = getSkin(preferredId);
      if (preferred != null) return preferred;
    }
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
    _defaultSkinId = skinId;
    defaultSkinSet = skinId;
    defaultSkinSets.add(skinId);
  }
}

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

_FakeWebUIStorage _sameNameSkins() => _FakeWebUIStorage(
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

Future<void> _pumpPage(
  WidgetTester tester,
  WebUIService service, {
  _FakeWebUIStorage? storage,
}) async {
  await tester.pumpWidget(
    ShadApp(
      onGenerateRoute: (settings) {
        if (settings.name == LauncherView.routeName) {
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => const Scaffold(body: Text('Dashboard')),
          );
        }
        if (settings.name == SkinView.routeName) {
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => const Scaffold(body: Text(_skinViewSentinel)),
          );
        }
        return null;
      },
      home: ScaffoldMessenger(
        child: SkinSelectorPage(
          settingsController: SettingsController(MockSettingsService()),
          webUIService: service,
          webUIStorage: storage ?? _FakeWebUIStorage(),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  late _RecordingUrlLauncher launcher;
  late UrlLauncherPlatform original;

  setUp(() {
    original = UrlLauncherPlatform.instance;
    launcher = _RecordingUrlLauncher();
    UrlLauncherPlatform.instance = launcher;
  });

  tearDown(() {
    UrlLauncherPlatform.instance = original;
  });

  testWidgets('dismissing skin actions does not stop the server', (
    tester,
  ) async {
    final service = _FakeWebUIService(serving: true);
    await _pumpPage(tester, service);

    await tester.tap(find.byTooltip('Skin actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop server'));
    await tester.pumpAndSettle();
    expect(find.text('Install skin'), findsNothing);
    expect(service.isServing, isTrue);

    await tester.tap(find.text('Stop server'));
    await tester.pumpAndSettle();
    expect(service.isServing, isFalse);
  });

  for (final platform in [
    TargetPlatform.iOS,
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets('live-camera controls on $platform follow platform support', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await _pumpPage(tester, _FakeWebUIService());
      await tester.pumpAndSettle();
      expect(
        find.text('Live camera access'),
        platform == TargetPlatform.iOS || platform == TargetPlatform.macOS
            ? findsOneWidget
            : findsNothing,
      );
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({platform}));
  }

  testWidgets('renders a "Go to skin" button below the skin selector', (
    tester,
  ) async {
    await _pumpPage(tester, _FakeWebUIService(serving: false));

    expect(find.text(_primaryActionLabel), findsOneWidget);
  });

  testWidgets('server controls are the quiet footer, not the primary action', (
    tester,
  ) async {
    await _pumpPage(tester, _FakeWebUIService(serving: true));

    expect(find.text('Stop server'), findsOneWidget);
    if (!Platform.isLinux) {
      expect(find.text('Open in browser'), findsOneWidget);
    }
    expect(find.text('Start server'), findsNothing);
    expect(find.text('Check for updates'), findsNothing);
    await tester.tap(find.byTooltip('Skin actions'));
    await tester.pumpAndSettle();
    expect(find.text('Check for updates'), findsOneWidget);
  });

  testWidgets('server footer offers "Start server" when stopped', (
    tester,
  ) async {
    await _pumpPage(tester, _FakeWebUIService(serving: false));

    expect(find.text('Start server'), findsOneWidget);
    expect(find.text('Stop server'), findsNothing);
  });

  testWidgets('running server controls fit a 320px screen', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = _FakeWebUIService(serving: true);
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Skin server running'), findsOneWidget);
    final status = tester.getRect(find.text('Skin server running'));
    expect(status.width, greaterThan(100));
    expect(status.left, greaterThanOrEqualTo(0));
    expect(status.right, lessThanOrEqualTo(320));
    for (final label in [
      if (!Platform.isLinux) 'Open in browser',
      'Stop server',
    ]) {
      await tester.ensureVisible(find.text(label));
      final action = tester.getRect(find.text(label));
      expect(action.left, greaterThanOrEqualTo(0));
      expect(action.right, lessThanOrEqualTo(320));
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    await tester.tap(find.text('Stop server'));
    await tester.pumpAndSettle();
    expect(service.isServing, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping "Go to skin" while serving opens the skin in-app '
      '(external browser on Linux)', (tester) async {
    await _pumpPage(tester, _FakeWebUIService(serving: true));

    final button = find.text(_primaryActionLabel);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pumpAndSettle();

    if (Platform.isLinux) {
      expect(launcher.launched, hasLength(1));
      expect(launcher.launched.single, contains('localhost:3000'));
      expect(find.text(_skinViewSentinel), findsNothing);
    } else {
      expect(find.text(_skinViewSentinel), findsOneWidget);
      expect(launcher.launched, isEmpty);
    }
  });

  testWidgets(
    'tapping "Go to skin" while stopped starts the selected skin then opens it',
    (tester) async {
      final service = _FakeWebUIService(serving: false);
      await _pumpPage(tester, service);

      final button = find.text(_primaryActionLabel);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      await tester.pumpAndSettle();

      expect(service.servedPaths, ['/tmp/streamline.js']);

      if (Platform.isLinux) {
        expect(launcher.launched, hasLength(1));
      } else {
        expect(find.text(_skinViewSentinel), findsOneWidget);
      }
    },
  );

  testWidgets('selecting a same-name fork serves and persists its exact copy', (
    tester,
  ) async {
    final service = _FakeWebUIService(serving: true);
    final storage = _sameNameSkins();
    await _pumpPage(tester, service, storage: storage);

    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.textContaining(
        'GitHub branch acme/fork-skin@dist · User-installed · alpha-fork',
      ),
    );
    await tester.pumpAndSettle();

    expect(service.servedPaths, ['/tmp/alpha-fork']);
    expect(storage.defaultSkinSets, ['alpha-fork']);
    expect(storage.defaultSkin!.id, 'alpha-fork');
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byType(DropdownButton<String>).first,
          )
          .value,
      'alpha-fork',
    );
  });

  testWidgets('selecting a skin while stopped persists its exact copy', (
    tester,
  ) async {
    final service = _FakeWebUIService();
    final storage = _sameNameSkins();
    await _pumpPage(tester, service, storage: storage);

    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.textContaining(
        'GitHub branch acme/fork-skin@dist · User-installed · alpha-fork',
      ),
    );
    await tester.pumpAndSettle();

    expect(service.servedPaths, isEmpty);
    expect(storage.defaultSkinSets, ['alpha-fork']);
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byType(DropdownButton<String>).first,
          )
          .value,
      'alpha-fork',
    );

    await tester.tap(find.text(_primaryActionLabel));
    await tester.pumpAndSettle();

    expect(service.servedPaths, ['/tmp/alpha-fork']);
    expect(storage.defaultSkinSets.last, 'alpha-fork');
  });
}
