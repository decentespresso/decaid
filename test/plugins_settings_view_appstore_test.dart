import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/account/account_page.dart';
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
  }) : plugins = List.of(plugins);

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
  bool isPluginLoaded(String pluginId) => false;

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

  group('setting display hints', () {
    PluginManifest hintsManifest() => PluginManifest(
      id: 'hints.reaplugin',
      name: 'Hints Plugin',
      author: 'Test',
      description: 'Test plugin',
      version: '1.0.0',
      apiVersion: 1,
      permissions: {},
      settings: {
        'Owner': {
          'type': 'enum',
          'label': 'Who adjusts the grinder',
          'values': ['off', 'grinder', 'decaid'],
          'default': 'off',
          'valueLabels': {'off': 'Just show the grinder', 'decaid': 'Decaid'},
        },
        'Mode': {
          'type': 'enum',
          'values': ['a', 'b'],
          'default': 'a',
          'valueLabels': {'a': 'Mode A', 'b': 'Mode B'},
          'valueDescriptions': {'b': 'The second mode'},
        },
        'InternalBlob': {'type': 'string', 'hidden': true},
        'HiddenInstances': {
          'type': 'string',
          'hidden': true,
          'multiline': true,
        },
        'HiddenMode': {
          'type': 'enum',
          'values': ['a', 'b'],
          'default': 'a',
          'hidden': true,
        },
        'Tuning': {'type': 'number', 'label': 'Tuning', 'advanced': true},
        'Instances': {
          'type': 'string',
          'label': 'Instances',
          'multiline': true,
        },
        'Notifications': {
          'type': 'boolean',
          'label': 'Notify',
          'default': false,
          'valueLabels': {'false': 'Keep quiet', 'true': 'Notify me'},
          'valueDescriptions': {'false': 'No notices', 'true': 'Send notices'},
        },
        'FallbackToggle': {
          'type': 'boolean',
          'label': 'Fallback toggle',
          'default': false,
          'valueLabels': {'false': 42, 'true': ''},
        },
      },
      api: PluginApi(endpoints: []),
    );

    Future<void> openHintsDialog(
      WidgetTester tester,
      Map<String, dynamic> settings, {
      PluginManifest? manifest,
    }) async {
      fakePluginLoaderService = FakePluginLoaderService(
        plugins: [manifest ?? hintsManifest()],
        settings: settings,
      );
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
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

    Finder field(String key, Type type) => find.descendant(
      of: find.byKey(ValueKey('plugin-setting-$key')),
      matching: find.byType(type),
    );

    testWidgets('hidden settings are not rendered or sent in the save patch', (
      tester,
    ) async {
      await openHintsDialog(tester, {'InternalBlob': '{"a":1}'});

      expect(
        find.byKey(const ValueKey('plugin-setting-InternalBlob')),
        findsNothing,
      );
      expect(find.text('InternalBlob'), findsNothing);
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, isEmpty);
    });

    testWidgets('hidden multiline settings are omitted from the save patch', (
      tester,
    ) async {
      await openHintsDialog(tester, {
        'HiddenInstances': '[{"host": ',
        'Owner': 'off',
      });

      expect(
        find.byKey(const ValueKey('plugin-setting-HiddenInstances')),
        findsNothing,
      );
      expect(
        tester
            .widget<ShadButton>(find.widgetWithText(ShadButton, 'Save'))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, {'Owner': 'off'});
    });

    testWidgets('hidden enum values are omitted from the save patch', (
      tester,
    ) async {
      await openHintsDialog(tester, {'HiddenMode': 'legacy', 'Owner': 'off'});

      expect(
        find.byKey(const ValueKey('plugin-setting-HiddenMode')),
        findsNothing,
      );
      expect(
        tester
            .widget<ShadButton>(find.widgetWithText(ShadButton, 'Save'))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, {'Owner': 'off'});
    });

    testWidgets('enum values show labels with the raw value as fallback', (
      tester,
    ) async {
      await openHintsDialog(tester, {});

      expect(find.text('Just show the grinder'), findsWidgets);
      expect(find.text('Default: Just show the grinder'), findsOneWidget);
      await tester.tap(find.byType(ShadSelect<String>));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(ShadOption<String>, 'grinder'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(ShadOption<String>, 'Decaid'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, {'Owner': 'decaid'});
    });

    testWidgets('enums with value descriptions render as choice cards', (
      tester,
    ) async {
      await openHintsDialog(tester, {});

      expect(find.byType(ShadRadioGroup<String>), findsOneWidget);
      expect(find.text('The second mode'), findsOneWidget);
      await tester.tap(find.text('Mode B'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, {'Mode': 'b'});
    });

    testWidgets('advanced settings sit in a collapsed Advanced section', (
      tester,
    ) async {
      await openHintsDialog(tester, {});

      expect(find.text('Advanced'), findsOneWidget);
      expect(find.text('Tuning'), findsNothing);
      await tester.tap(find.text('Advanced'));
      await tester.pumpAndSettle();
      expect(find.text('Tuning'), findsOneWidget);
    });

    testWidgets('multiline strings use a multi-line field', (tester) async {
      await openHintsDialog(tester, {});

      final input = tester.widget<ShadInput>(field('Instances', ShadInput));
      expect(input.maxLines, isNull);
      expect(input.minLines, greaterThan(1));
    });

    testWidgets(
      'boolean settings render valueLabels and valueDescriptions and fall back',
      (tester) async {
        await openHintsDialog(tester, {});

        expect(find.text('Keep quiet'), findsOneWidget);
        expect(find.text('No notices'), findsOneWidget);
        expect(find.text('Disabled'), findsOneWidget);

        final toggle = field('Notifications', ShadSwitch);
        await tester.tap(toggle);
        await tester.pump();
        expect(find.text('Notify me'), findsOneWidget);
        expect(find.text('Send notices'), findsOneWidget);

        await tester.tap(find.widgetWithText(ShadButton, 'Save'));
        await tester.pumpAndSettle();
        expect(fakePluginLoaderService.savedSettings, {'Notifications': true});
      },
    );

    testWidgets('boolean valueLabels accept actual bool map keys', (
      tester,
    ) async {
      final manifest = PluginManifest(
        id: 'bool-keys.reaplugin',
        name: 'Bool Keys Plugin',
        author: 'Test',
        description: 'Test plugin',
        version: '1.0.0',
        apiVersion: 1,
        permissions: {},
        settings: {
          'Toggle': {
            'type': 'boolean',
            'label': 'Toggle',
            'default': false,
            'valueLabels': {false: 'Actually off', true: 'Actually on'},
          },
        },
        api: PluginApi(endpoints: []),
      );
      await openHintsDialog(tester, {}, manifest: manifest);

      expect(find.text('Actually off'), findsOneWidget);
      await tester.tap(field('Toggle', ShadSwitch));
      await tester.pump();
      expect(find.text('Actually on'), findsOneWidget);
    });

    testWidgets(
      'multiline strings are presentation-only and accept JSON-looking drafts',
      (tester) async {
        await openHintsDialog(tester, {'Instances': '[{"host": '});
        final input = field('Instances', EditableText);

        expect(find.text('Not valid JSON'), findsNothing);
        expect(
          tester
              .widget<ShadButton>(find.widgetWithText(ShadButton, 'Save'))
              .onPressed,
          isNotNull,
        );

        await tester.enterText(input, '[draft]');
        await tester.pump();
        expect(find.text('Not valid JSON'), findsNothing);
        expect(
          tester
              .widget<ShadButton>(find.widgetWithText(ShadButton, 'Save'))
              .onPressed,
          isNotNull,
        );
        await tester.tap(find.widgetWithText(ShadButton, 'Save'));
        await tester.pumpAndSettle();
        expect(fakePluginLoaderService.savedSettings, {'Instances': '[draft]'});
      },
    );

    testWidgets('multiline hint is ignored for non-string settings', (
      tester,
    ) async {
      final manifest = PluginManifest(
        id: 'multiline-types.reaplugin',
        name: 'Multiline Types Plugin',
        author: 'Test',
        description: 'Test plugin',
        version: '1.0.0',
        apiVersion: 1,
        permissions: {},
        settings: {
          'Profile': {
            'type': 'enum',
            'label': 'Profile',
            'values': ['[expert]', 'basic'],
            'multiline': true,
          },
          'Count': {'type': 'number', 'label': 'Count', 'multiline': true},
          'Enabled': {
            'type': 'boolean',
            'label': 'Enabled',
            'default': false,
            'multiline': true,
          },
        },
        api: PluginApi(endpoints: []),
      );

      await openHintsDialog(tester, {
        'Profile': '[expert]',
        'Count': 2,
        'Enabled': false,
      }, manifest: manifest);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plugin-setting-Profile')),
          matching: find.byType(ShadSelect<String>),
        ),
        findsOneWidget,
      );
      final countInput = tester.widget<ShadInput>(field('Count', ShadInput));
      expect(countInput.maxLines, 1);
      expect(countInput.minLines, isNull);

      await tester.tap(find.byType(ShadSelect<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ShadOption<String>, 'basic'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ShadButton, 'Save'));
      await tester.pumpAndSettle();

      expect(fakePluginLoaderService.savedSettings, {
        'Profile': 'basic',
        'Count': 2,
        'Enabled': false,
      });
    });

    testWidgets('multiline hint is ignored for secure settings', (
      tester,
    ) async {
      final manifest = PluginManifest(
        id: 'secure-multiline.reaplugin',
        name: 'Secure Multiline Plugin',
        author: 'Test',
        description: 'Test plugin',
        version: '1.0.0',
        apiVersion: 1,
        permissions: {},
        settings: {
          'ApiToken': {
            'type': 'string',
            'label': 'API token',
            'secure': true,
            'multiline': true,
          },
        },
        api: PluginApi(endpoints: []),
      );

      await openHintsDialog(tester, {
        'ApiToken': {'isSet': true},
      }, manifest: manifest);

      final input = tester.widget<ShadInput>(field('ApiToken', ShadInput));
      expect(input.obscureText, isTrue);
      expect(input.maxLines, 1);
      expect(input.minLines, isNull);
    });

    testWidgets(
      'advanced secure replacement survives collapsing and reopening',
      (tester) async {
        final manifest = PluginManifest(
          id: 'advanced-secure.reaplugin',
          name: 'Advanced Secure Plugin',
          author: 'Test',
          description: 'Test plugin',
          version: '1.0.0',
          apiVersion: 1,
          permissions: {},
          settings: {
            'ApiToken': {
              'type': 'string',
              'label': 'API token',
              'secure': true,
              'advanced': true,
            },
          },
          api: PluginApi(endpoints: []),
        );

        await openHintsDialog(tester, {
          'ApiToken': {'isSet': true},
        }, manifest: manifest);

        await tester.tap(find.text('Advanced'));
        await tester.pumpAndSettle();
        final input = field('ApiToken', EditableText);
        await tester.enterText(input, 'replacement-token');
        await tester.pump();

        await tester.tap(find.text('Advanced'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('plugin-setting-ApiToken')),
          findsNothing,
        );
        await tester.tap(find.text('Advanced'));
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<EditableText>(field('ApiToken', EditableText))
              .controller
              .text,
          'replacement-token',
        );
        await tester.tap(find.widgetWithText(ShadButton, 'Save'));
        await tester.pumpAndSettle();
        expect(fakePluginLoaderService.savedSettings, {
          'ApiToken': 'replacement-token',
        });
      },
    );
  });
}
