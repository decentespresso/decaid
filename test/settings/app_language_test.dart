import 'dart:convert';

import 'package:flutter/material.dart' hide Router;
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/settings/app_language.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart';
import 'package:reaprime/src/settings/settings_view.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../helpers/mock_device_scanner.dart';
import '../helpers/mock_settings_service.dart';

class _WebUI extends Fake implements WebUIService {
  @override
  String serverPath() => '/';
}

class _Storage extends Fake implements WebUIStorage {}

const _traditional = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');

void main() {
  setUpAll(() async {
    for (final language in ['de', 'zh']) {
      await GlobalShadLocalizations.delegate.load(Locale(language));
    }
  });

  group('resolveAppLocale', () {
    Locale resolve(List<Locale> preferred) =>
        resolveAppLocale(preferred, AppLocalizations.supportedLocales);

    test('matches supported system languages', () {
      expect(resolve(const [Locale('de', 'AT')]), const Locale('de'));
      expect(resolve(const [Locale('zh', 'CN')]), const Locale('zh'));
      expect(
        resolve(const [
          Locale.fromSubtags(
            languageCode: 'zh',
            scriptCode: 'Hans',
            countryCode: 'CN',
          ),
        ]),
        const Locale('zh'),
      );
    });

    test('uses Traditional Chinese for its script and regions', () {
      expect(resolve(const [_traditional]), _traditional);
      for (final region in ['TW', 'HK', 'MO']) {
        expect(resolve([Locale('zh', region)]), _traditional);
      }
    });

    test('honours the next preference, then falls back to English', () {
      expect(resolve(const [Locale('fr'), Locale('de')]), const Locale('de'));
      expect(resolve(const [Locale('fr')]), const Locale('en'));
    });
  });

  test(
    'language persists and unknown stored values follow the system',
    () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final service = SharedPreferencesSettingsService();
      expect(await service.language(), AppLanguage.system);
      await service.updateLanguage(AppLanguage.traditionalChinese);
      expect(await service.language(), AppLanguage.traditionalChinese);
      await service.prefs.setString(SettingsKeys.language.name, 'xx');
      expect(await service.language(), AppLanguage.system);
    },
  );

  test('REST settings round-trip language and reject invalid values', () async {
    final controller = SettingsController(MockSettingsService());
    await controller.loadSettings();
    final scanner = MockDeviceScanner();
    addTearDown(controller.dispose);
    addTearDown(scanner.dispose);
    final router = Router().plus;
    SettingsHandler(
      controller: controller,
      service: _WebUI(),
      webUIStorage: _Storage(),
      deviceScanner: scanner,
    ).addRoutes(router);
    final uri = Uri.parse('http://localhost/api/v1/settings');
    Future<int> post(Object? language) async => (await router.call(
      Request('POST', uri, body: jsonEncode({'language': language})),
    )).statusCode;
    Future<Object?> read() async {
      final response = await router.call(Request('GET', uri));
      return (jsonDecode(await response.readAsString()) as Map)['language'];
    }

    expect(await read(), 'system');
    expect(await post('zh-Hant'), 200);
    expect(await read(), 'zh-Hant');
    expect(await post('xx'), 400);
    expect(await post(1), 400);
    expect(await read(), 'zh-Hant');
  });

  Future<SettingsController> pumpSettings(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = SettingsController(MockSettingsService());
    await controller.loadSettings();
    final presence = PresenceController(
      de1Controller: De1Controller(controller: DeviceController(const [])),
      settingsController: controller,
    );
    addTearDown(presence.dispose);
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: controller,
        builder: (_, _) => ShadApp(
          locale: controller.language.locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          localeListResolutionCallback: resolveAppLocale,
          home: SettingsView(
            controller: controller,
            presenceController: presence,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('settings follow the system language', (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale('de', 'DE')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpSettings(tester);
    expect(find.text('Einstellungen'), findsOneWidget);
    expect(find.text('Systemstandard'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('picker switches between both Chinese scripts', (tester) async {
    final controller = await pumpSettings(tester);
    await tester.tap(find.text('Language'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('繁體中文'));
    await tester.pumpAndSettle();
    expect(controller.language, AppLanguage.traditionalChinese);
    expect(find.text('設定'), findsOneWidget);

    await tester.tap(find.text('語言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('简体中文'));
    await tester.pumpAndSettle();
    expect(find.text('设定'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the language dialog turns translation flagging on and off', (
    tester,
  ) async {
    final controller = await pumpSettings(tester);
    expect(controller.flagTranslations, isFalse);
    for (final enabled in [true, false]) {
      await tester.tap(find.text('Language'));
      await tester.pumpAndSettle();
      final toggle = find.text('Flag Wrong Translations');
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.flagTranslations, enabled);
      expect(toggle, findsNothing);
    }
    expect(tester.takeException(), isNull);
  });
}
