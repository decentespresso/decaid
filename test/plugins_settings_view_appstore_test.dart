import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/account/account_page.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/settings/plugins_settings_view.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class FakePluginLoaderService extends Fake implements PluginLoaderService {
  FakePluginLoaderService({
    List<PluginManifest> plugins = const [],
    this.settings = const {},
    this.initialization,
    this.loaded = false,
  }) : plugins = List.of(plugins);

  final bool loaded;
  final List<PluginManifest> plugins;
  final Map<String, dynamic> settings;
  final Future<void>? initialization;
  Map<String, dynamic>? savedSettings;
  int saveCallCount = 0;
  int initializeCallCount = 0;

  @override
  Future<void> initialize() async {
    initializeCallCount++;
    if (initialization != null) await initialization;
  }

  @override
  String get hostVersion => '0.9.5';

  @override
  List<PluginManifest> get availablePlugins => plugins;

  @override
  List<PluginBlockedHeader> get blockedPlugins => const [];

  @override
  PluginBlockedHeader? blockedPluginHeader(String pluginId) => null;

  @override
  bool isPluginBlocked(String pluginId) => false;

  @override
  List<PluginBlockedBundleUpdate> get blockedBundleUpdates => const [];

  @override
  PluginBlockedBundleUpdate? blockedBundleUpdate(String pluginId) => null;

  @override
  bool isPluginLoaded(String pluginId) => loaded;

  @override
  bool machineControlGranted(String pluginId) => false;

  @override
  Future<bool> shouldAutoLoad(String pluginId) async => false;

  @override
  PluginManifest? getPluginManifest(String pluginId) {
    for (final plugin in plugins) {
      if (plugin.id == pluginId) return plugin;
    }
    return null;
  }

  @override
  Future<Map<String, dynamic>> pluginSettings(String pluginId) async =>
      settings;

  @override
  Future<void> savePluginSettings(
    String pluginId,
    Map<String, dynamic> settings,
  ) async {
    saveCallCount++;
    savedSettings = settings;
  }
}

class FakeDecentAccountService extends Fake implements DecentAccountService {
  FakeDecentAccountService(this.status);

  final DecentAccountStatus status;
  int verificationCallCount = 0;

  @override
  Future<DecentAccountStatus> verifyStoredCredentialsStatus() async {
    verificationCallCount++;
    return status;
  }
}

Future<void> _openPluginSettings(WidgetTester tester) async {
  await tester.tap(find.byIcon(LucideIcons.ellipsisVertical));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Settings'));
  await tester.pumpAndSettle();
}

void main() {
  late FakePluginLoaderService fakePluginLoaderService;

  setUp(() {
    fakePluginLoaderService = FakePluginLoaderService();
  });

  group('PluginsSettingsView install button visibility', () {
    testWidgets('shows install button by default', (tester) async {
      await tester.pumpWidget(
        ShadApp(
          home: PluginsSettingsView(
            pluginLoaderService: fakePluginLoaderService,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Plugin actions'));
      await tester.pumpAndSettle();
      expect(find.text('Install plugin'), findsOneWidget);
      expect(find.text('Refresh plugins'), findsOneWidget);
    });

    testWidgets('hides install button when allowInstall is false', (
      tester,
    ) async {
      await tester.pumpWidget(
        ShadApp(
          home: PluginsSettingsView(
            pluginLoaderService: fakePluginLoaderService,
            allowInstall: false,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Plugin actions'));
      await tester.pumpAndSettle();
      expect(find.text('Install plugin'), findsNothing);
      expect(find.text('Refresh plugins'), findsOneWidget);
    });
  });

  testWidgets('waits for initialization before exposing discovered plugins', (
    tester,
  ) async {
    final ready = Completer<void>();
    fakePluginLoaderService = FakePluginLoaderService(
      initialization: ready.future,
    );

    await tester.pumpWidget(
      ShadApp(
        home: PluginsSettingsView(pluginLoaderService: fakePluginLoaderService),
      ),
    );
    await tester.pump();

    expect(fakePluginLoaderService.initializeCallCount, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final actionsButton = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Plugin actions',
    );
    expect(tester.widget<IconButton>(actionsButton).onPressed, isNull);

    fakePluginLoaderService.plugins.add(
      PluginManifest(
        id: 'ready.reaplugin',
        name: 'Ready Plugin',
        author: 'Test',
        description: 'Loaded after initialization',
        version: '1.0.0',
        apiVersion: 1,
        permissions: {},
        settings: {},
        api: PluginApi(endpoints: []),
      ),
    );
    ready.complete();
    await tester.pumpAndSettle();

    expect(find.text('Ready Plugin'), findsOneWidget);
    expect(tester.widget<IconButton>(actionsButton).onPressed, isNotNull);
  });

  testWidgets('shows a retry state when initialization fails', (tester) async {
    final failed = Completer<void>();
    fakePluginLoaderService = FakePluginLoaderService(
      initialization: failed.future,
    );

    await tester.pumpWidget(
      ShadApp(
        home: PluginsSettingsView(pluginLoaderService: fakePluginLoaderService),
      ),
    );
    failed.completeError(StateError('scan failed'));
    await tester.pumpAndSettle();

    expect(find.text('Plugins unavailable'), findsOneWidget);
    expect(find.widgetWithText(ShadButton, 'Retry'), findsOneWidget);
  });

  testWidgets('renders manifest permission wire names', (tester) async {
    final manifest = PluginManifest(
      id: 'proxy.reaplugin',
      name: 'Proxy Plugin',
      author: 'Test',
      description: 'Test plugin',
      version: '1.0.0',
      apiVersion: 1,
      permissions: {PluginPermissions.proxyDecentApi},
      settings: {},
      api: PluginApi(endpoints: []),
    );

    fakePluginLoaderService = FakePluginLoaderService(plugins: [manifest]);

    await tester.pumpWidget(
      ShadApp(
        home: PluginsSettingsView(
          pluginLoaderService: fakePluginLoaderService,
          allowInstall: false,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('proxy.decent_api'), findsOneWidget);
    expect(find.text('proxyDecentApi'), findsNothing);
  });

  PluginManifest accountProxyManifest({bool hasSettings = true}) =>
      PluginManifest(
        id: 'account.reaplugin',
        name: 'Account Plugin',
        author: 'Test',
        description: 'Test plugin',
        version: '1.0.0',
        apiVersion: 1,
        permissions: {PluginPermissions.proxyDecentApiWrite},
        settings: hasSettings
            ? {
                'AutoUpload': {'type': 'boolean', 'default': false},
              }
            : {},
        api: PluginApi(endpoints: []),
      );

  Future<FakeDecentAccountService> openAccountProxySettings(
    WidgetTester tester, {
    required DecentAccountStatus status,
    bool hasSettings = true,
  }) async {
    final accountService = FakeDecentAccountService(status);
    fakePluginLoaderService = FakePluginLoaderService(
      plugins: [accountProxyManifest(hasSettings: hasSettings)],
    );
    await tester.pumpWidget(
      ShadApp(
        builder: (_, child) => ScaffoldMessenger(child: child!),
        onGenerateRoute: (settings) {
          if (settings.name == AccountPage.routeName) {
            return MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => const Scaffold(body: Text('Account page')),
            );
          }
          return null;
        },
        home: PluginsSettingsView(
          pluginLoaderService: fakePluginLoaderService,
          decentAccountService: accountService,
          allowInstall: false,
        ),
      ),
    );
    await tester.pump();
    await _openPluginSettings(tester);
    return accountService;
  }

  testWidgets('shows logged-in status for Decent account plugins', (
    tester,
  ) async {
    final accountService = await openAccountProxySettings(
      tester,
      status: DecentAccountStatus.authenticated,
    );

    expect(find.text('Decent account'), findsOneWidget);
    expect(find.text('Logged In'), findsOneWidget);
    expect(find.text('Account settings'), findsNothing);
    expect(accountService.verificationCallCount, 1);
  });

  testWidgets('caps the settings dialog width on large screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await openAccountProxySettings(
      tester,
      status: DecentAccountStatus.authenticated,
    );

    final content = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(ListView),
    );
    expect(tester.getSize(content).width, lessThanOrEqualTo(800));
  });

  testWidgets('logged-out account action opens Account without saving', (
    tester,
  ) async {
    final accountService = await openAccountProxySettings(
      tester,
      status: DecentAccountStatus.unauthenticated,
    );

    expect(find.text('Not Logged In'), findsOneWidget);
    expect(find.text('Account settings'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ShadSwitch),
      ),
    );
    await tester.tap(find.text('Account settings'));
    await tester.pumpAndSettle();

    expect(find.text('Account page'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(fakePluginLoaderService.saveCallCount, 0);
    expect(accountService.verificationCallCount, 1);
  });

  testWidgets('shows unavailable when account validation is indeterminate', (
    tester,
  ) async {
    final accountService = await openAccountProxySettings(
      tester,
      status: DecentAccountStatus.indeterminate,
    );

    expect(find.text('Account status unavailable'), findsOneWidget);
    expect(find.text('Not Logged In'), findsNothing);
    expect(find.text('Account settings'), findsNothing);
    expect(accountService.verificationCallCount, 1);
  });

  testWidgets('shows account status when proxy plugin has no settings', (
    tester,
  ) async {
    await openAccountProxySettings(
      tester,
      status: DecentAccountStatus.authenticated,
      hasSettings: false,
    );

    expect(find.text('Decent account'), findsOneWidget);
    expect(find.text('Logged In'), findsOneWidget);
    expect(find.text('This plugin has no configurable settings'), findsNothing);
  });

  PluginManifest enumManifest({bool includeDefault = true}) => PluginManifest(
    id: 'enum.reaplugin',
    name: 'Enum Plugin',
    author: 'Test',
    description: 'Test plugin',
    version: '1.0.0',
    apiVersion: 1,
    permissions: {},
    settings: {
      'Roast': {
        'type': 'enum',
        'values': ['Light', 'Medium', 'Dark'],
        if (includeDefault) 'default': 'Medium',
      },
    },
    api: PluginApi(endpoints: []),
  );

  Future<void> openEnumSettingsDialog(
    WidgetTester tester,
    Map<String, dynamic> settings, {
    bool includeDefault = true,
  }) async {
    fakePluginLoaderService = FakePluginLoaderService(
      plugins: [enumManifest(includeDefault: includeDefault)],
      settings: settings,
    );

    await tester.pumpWidget(
      ShadApp(
        builder: (_, child) => ScaffoldMessenger(child: child!),
        home: PluginsSettingsView(
          pluginLoaderService: fakePluginLoaderService,
          allowInstall: false,
        ),
      ),
    );
    await tester.pump();
    await _openPluginSettings(tester);
  }

  testWidgets('selects and saves enum settings', (tester) async {
    await openEnumSettingsDialog(tester, {'Roast': 'Light'});

    expect(find.byType(ShadSelect<String>), findsOneWidget);
    expect(find.text('Light'), findsOneWidget);
    await tester.tap(find.byType(ShadSelect<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ShadOption<String>, 'Dark'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ShadButton, 'Save'));
    await tester.pumpAndSettle();

    expect(fakePluginLoaderService.savedSettings, {'Roast': 'Dark'});
  });

  testWidgets('replaces an invalid enum setting with its valid default', (
    tester,
  ) async {
    await openEnumSettingsDialog(tester, {'Roast': 'Obsolete'});

    expect(find.text('Medium'), findsOneWidget);
    await tester.tap(find.widgetWithText(ShadButton, 'Save'));
    await tester.pumpAndSettle();

    expect(fakePluginLoaderService.savedSettings, {'Roast': 'Medium'});
  });

  testWidgets('clears an invalid enum setting without a valid default', (
    tester,
  ) async {
    await openEnumSettingsDialog(tester, {
      'Roast': 'Obsolete',
    }, includeDefault: false);

    await tester.tap(find.widgetWithText(ShadButton, 'Save'));
    await tester.pumpAndSettle();

    expect(fakePluginLoaderService.savedSettings, {'Roast': null});
  });

  testWidgets('does not persist an untouched enum default', (tester) async {
    await openEnumSettingsDialog(tester, {});

    expect(find.text('Medium'), findsOneWidget);
    await tester.tap(find.widgetWithText(ShadButton, 'Save'));
    await tester.pumpAndSettle();

    expect(fakePluginLoaderService.savedSettings, isEmpty);
  });

  PluginManifest secureManifest() => PluginManifest(
    id: 'secure.reaplugin',
    name: 'Secure Plugin',
    author: 'Test',
    description: 'Test plugin',
    version: '1.0.0',
    apiVersion: 1,
    permissions: {},
    settings: {
      'Password': {'type': 'string', 'secure': true},
    },
    api: PluginApi(endpoints: []),
  );

  Future<void> openSecureSettingsDialog(
    WidgetTester tester, {
    required Map<String, dynamic> settings,
  }) async {
    fakePluginLoaderService = FakePluginLoaderService(
      plugins: [secureManifest()],
      settings: settings,
    );
    await tester.pumpWidget(
      ShadApp(
        builder: (_, child) => ScaffoldMessenger(child: child!),
        home: PluginsSettingsView(
          pluginLoaderService: fakePluginLoaderService,
          allowInstall: false,
        ),
      ),
    );
    await tester.pump();
    await _openPluginSettings(tester);
  }

  testWidgets('clears a stored secure setting explicitly', (tester) async {
    await openSecureSettingsDialog(
      tester,
      settings: {
        'Password': {'isSet': true},
      },
    );

    await tester.tap(find.byTooltip('Clear saved value'));
    await tester.tap(find.widgetWithText(ShadButton, 'Save'));
    await tester.pumpAndSettle();

    expect(fakePluginLoaderService.savedSettings, {'Password': null});
  });

  testWidgets(
    'secure setting: replacing then erasing the typed value preserves the '
    'stored credential on Save',
    (tester) async {
      await openSecureSettingsDialog(
        tester,
        settings: {
          'Password': {'isSet': true},
        },
      );

      final input = find.byType(ShadInput);
      await tester.enterText(input, 'replacement');
      await tester.enterText(input, '');
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, {
        'Password': {'isSet': true},
      });
    },
  );

  testWidgets(
    'secure setting: Cancel after typing never calls savePluginSettings',
    (tester) async {
      await openSecureSettingsDialog(
        tester,
        settings: {
          'Password': {'isSet': true},
        },
      );

      await tester.enterText(find.byType(ShadInput), 'replacement');
      await tester.tap(find.widgetWithText(ShadButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.saveCallCount, 0);
      expect(fakePluginLoaderService.savedSettings, isNull);
    },
  );

  testWidgets('secure setting: typed replacement is committed on Save', (
    tester,
  ) async {
    await openSecureSettingsDialog(
      tester,
      settings: {
        'Password': {'isSet': true},
      },
    );

    await tester.enterText(find.byType(ShadInput), 'new-secret');
    await tester.tap(find.widgetWithText(ShadButton, 'Save'));
    await tester.pumpAndSettle();

    expect(fakePluginLoaderService.savedSettings, {'Password': 'new-secret'});
  });

  testWidgets(
    'secure setting: typing then erasing with no stored credential never '
    'sends an unintended clear',
    (tester) async {
      await openSecureSettingsDialog(
        tester,
        settings: {
          'Password': {'isSet': false},
        },
      );

      final input = find.byType(ShadInput);
      await tester.enterText(input, 'typo');
      await tester.enterText(input, '');
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, {
        'Password': {'isSet': false},
      });
    },
  );

  testWidgets('secure number and boolean settings stay obscured and typed', (
    tester,
  ) async {
    final manifest = PluginManifest(
      id: 'typed-secure.reaplugin',
      name: 'Typed Secure Plugin',
      author: 'Test',
      description: 'Test plugin',
      version: '1.0.0',
      apiVersion: 1,
      permissions: {},
      settings: {
        'NumberSecret': {'type': 'number', 'secure': true},
        'BooleanSecret': {'type': 'boolean', 'secure': true},
      },
      api: PluginApi(endpoints: []),
    );
    fakePluginLoaderService = FakePluginLoaderService(
      plugins: [manifest],
      settings: {
        'NumberSecret': {'isSet': true},
        'BooleanSecret': {'isSet': true},
      },
    );
    await tester.pumpWidget(
      ShadApp(
        builder: (_, child) => ScaffoldMessenger(child: child!),
        home: PluginsSettingsView(
          pluginLoaderService: fakePluginLoaderService,
          allowInstall: false,
        ),
      ),
    );
    await tester.pump();
    await _openPluginSettings(tester);

    final inputs = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(ShadInput),
    );
    expect(inputs, findsNWidgets(2));
    expect(
      tester.widgetList<ShadInput>(inputs).every((input) => input.obscureText),
      isTrue,
    );
    await tester.enterText(inputs.at(0), '42');
    await tester.enterText(inputs.at(1), 'true');
    await tester.tap(find.widgetWithText(ShadButton, 'Save'));
    await tester.pumpAndSettle();

    expect(fakePluginLoaderService.savedSettings, {
      'NumberSecret': 42,
      'BooleanSecret': true,
    });
  });

  group('plugin-level surfaces', () {
    PluginManifest surfacesManifest() => PluginManifest.fromJson({
      'id': 'e64.reaplugin',
      'name': 'E64',
      'author': 'Test',
      'description': 'Test plugin',
      'version': '1.0.0',
      'apiVersion': 1,
      'permissions': ['api'],
      'settings': <String, dynamic>{},
      'api': [
        for (final id in ['setup', 'prefs', 'diag'])
          {'id': id, 'type': 'http', 'data': <String, dynamic>{}},
      ],
      'surfaces': [
        {'id': 'setup', 'role': 'setup', 'endpoint': 'setup'},
        {'id': 'settings', 'role': 'settings', 'endpoint': 'prefs'},
        {'id': 'diagnostics', 'role': 'diagnostics', 'endpoint': 'diag'},
      ],
    });

    Future<List<Uri>> pumpSurfaces(
      WidgetTester tester, {
      required bool loaded,
      PluginManifest? manifest,
      NotificationCenter? notifications,
    }) async {
      final opened = <Uri>[];
      fakePluginLoaderService = FakePluginLoaderService(
        plugins: [manifest ?? surfacesManifest()],
        loaded: loaded,
      );
      await tester.pumpWidget(
        ShadApp(
          builder: (_, child) => ScaffoldMessenger(child: child!),
          home: PluginsSettingsView(
            pluginLoaderService: fakePluginLoaderService,
            allowInstall: false,
            notifications: notifications,
            surfaceLauncher: (uri) async {
              opened.add(uri);
              return true;
            },
          ),
        ),
      );
      await tester.pump();
      return opened;
    }

    testWidgets('a loaded plugin offers Set up, Settings and Diagnostics', (
      tester,
    ) async {
      final opened = await pumpSurfaces(tester, loaded: true);

      for (final label in ['Set up', 'Settings', 'Diagnostics']) {
        await tester.tap(find.widgetWithText(ShadButton, label));
        await tester.pump();
      }

      expect(opened.map((uri) => uri.toString()), [
        'http://localhost:8080/api/v1/plugins/e64.reaplugin/setup?ui=1&surface=setup',
        'http://localhost:8080/api/v1/plugins/e64.reaplugin/prefs?ui=1&surface=settings',
        'http://localhost:8080/api/v1/plugins/e64.reaplugin/diag?ui=1&surface=diagnostics',
      ]);
    });

    testWidgets('an unloaded plugin offers no surface buttons', (tester) async {
      await pumpSurfaces(tester, loaded: false);

      expect(find.widgetWithText(ShadButton, 'Set up'), findsNothing);
      expect(find.widgetWithText(ShadButton, 'Diagnostics'), findsNothing);
    });

    testWidgets('multiple diagnostics surfaces show labels or ids', (
      tester,
    ) async {
      final manifest = PluginManifest.fromJson({
        'id': 'multi.reaplugin',
        'name': 'Multi diagnostics',
        'author': 'Test',
        'description': 'Test plugin',
        'version': '1.0.0',
        'apiVersion': 1,
        'permissions': ['api'],
        'settings': <String, dynamic>{},
        'api': [
          for (final id in ['diag1', 'diag2', 'diag3'])
            {'id': id, 'type': 'http', 'data': <String, dynamic>{}},
        ],
        'surfaces': [
          {
            'id': 'connection',
            'role': 'diagnostics',
            'endpoint': 'diag1',
            'label': 'Connection',
          },
          {
            'id': 'device',
            'role': 'diagnostics',
            'endpoint': 'diag2',
            'label': 'Device',
          },
          {'id': 'raw-id', 'role': 'diagnostics', 'endpoint': 'diag3'},
        ],
      });
      final opened = await pumpSurfaces(
        tester,
        loaded: true,
        manifest: manifest,
      );

      for (final label in [
        'Diagnostics · Connection',
        'Diagnostics · Device',
        'Diagnostics · raw-id',
      ]) {
        await tester.tap(find.widgetWithText(ShadButton, label));
        await tester.pump();
      }
      expect(opened.map((uri) => uri.queryParameters['surface']), [
        'connection',
        'device',
        'raw-id',
      ]);
    });

    testWidgets('a setup notice shows a Needs setup badge with its reason', (
      tester,
    ) async {
      final center = NotificationCenter();
      addTearDown(center.dispose);
      await pumpSurfaces(tester, loaded: false, notifications: center);
      expect(find.text('Needs setup'), findsNothing);

      await tester.runAsync(
        () => center.publish(
          NativeNotification(
            namespace: NotificationNamespace.plugin,
            sourceId: 'e64.reaplugin',
            sourceName: 'E64',
            id: 'setup',
            message: 'Enter the grinder address',
            actions: const [
              NotificationAction(
                id: 'open',
                label: 'Set up',
                type: NotificationActionType.openPluginSurface,
                href: '/api/v1/plugins/e64.reaplugin/setup?ui=1&surface=setup',
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Needs setup'), findsOneWidget);
      expect(find.text('Enter the grinder address'), findsOneWidget);

      await tester.runAsync(
        () => center.removeSource(
          NotificationNamespace.plugin,
          'e64.reaplugin',
          'setup',
        ),
      );
      await tester.pump();
      expect(find.text('Needs setup'), findsNothing);
    });
  });
}
