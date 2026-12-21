import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/services/android_updater.dart';
import 'package:reaprime/src/services/macos_updater.dart';
import 'package:reaprime/src/services/update_check_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_view.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_settings_service.dart';

class _RecordingUpdater extends AndroidUpdater {
  _RecordingUpdater() : super(owner: 'tadelv', repo: 'reaprime');
  int checkCalls = 0;
  Object? checkError;
  UpdateInfo? updateInfo;

  @override
  Future<UpdateInfo?> checkForUpdate(
    String v, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async {
    checkCalls++;
    if (checkError != null) throw checkError!;
    return updateInfo;
  }

  @override
  void dispose() {}
}

class _OfflineContentStorage extends WebUIStorage {
  _OfflineContentStorage(super.settingsController);

  Object? downloadError;
  int downloadCalls = 0;

  @override
  Future<void> updateAllSkins() => downloadRemoteSkins();

  @override
  Future<void> downloadRemoteSkins() async {
    downloadCalls++;
    if (downloadError != null) throw downloadError!;
  }
}

const _channel = MethodChannel('net.tadel.reaprime/macos_updater');

Future<(UpdateCheckService, _RecordingUpdater)> _pumpSettingsView(
  WidgetTester tester,
  List<MethodCall> calls, {
  required bool macos,
  bool initializeService = false,
  bool sparkleConfigureFails = false,
  bool sparkleCheckThrows = false,
  bool serviceIsMacOS = false,
  bool externallyManaged = false,
}) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
        calls.add(call);
        if (sparkleConfigureFails && call.method == 'configure') {
          throw PlatformException(code: 'configure_failed');
        }
        if (sparkleCheckThrows && call.method == 'checkForUpdates') {
          throw PlatformException(code: 'check_failed');
        }
        return null;
      });

  final settingsController = SettingsController(MockSettingsService());
  await settingsController.loadSettings();

  final presenceController = PresenceController(
    de1Controller: De1Controller(controller: DeviceController(const [])),
    settingsController: settingsController,
  );
  final webUIStorage = _OfflineContentStorage(settingsController);
  final updater = _RecordingUpdater();
  final updateCheckService = UpdateCheckService(
    settingsService: MockSettingsService(),
    webUIStorage: webUIStorage,
    updater: updater,
    platformIsAndroid: false,
    platformIsMacOS: serviceIsMacOS,
    externallyManaged: externallyManaged,
  );
  if (initializeService) {
    await updateCheckService.initialize();
  }

  final macosUpdater = MacOSUpdater(supported: macos);
  try {
    await macosUpdater.configure(
      automaticChecks: settingsController.automaticUpdateCheck,
      channel: settingsController.updateChannel,
    );
  } catch (_) {}

  await tester.pumpWidget(
    ShadApp(
      home: ScaffoldMessenger(
        child: SettingsView(
          controller: settingsController,
          updateCheckService: updateCheckService,
          macosUpdater: macosUpdater,
          presenceController: presenceController,
          webUIStorage: webUIStorage,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  addTearDown(() {
    updateCheckService.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  return (updateCheckService, updater);
}

void main() {
  group('SettingsView updates', () {
    testWidgets('skin Retry remains accessible after the app-update dialog', (
      tester,
    ) async {
      final (_, updater) = await _pumpSettingsView(tester, [], macos: false);
      updater.updateInfo = UpdateInfo(
        version: '99.0.0',
        downloadUrl: 'https://example.test/update.apk',
        releaseNotes: '',
        isPrerelease: false,
        tagName: 'v99.0.0',
      );
      final storage =
          tester.widget<SettingsView>(find.byType(SettingsView)).webUIStorage!
              as _OfflineContentStorage;
      storage.downloadError = const SocketException('private host lookup');

      await tester.tap(find.text('Check for updates'));
      await tester.pumpAndSettle();
      expect(find.text('Update Available'), findsOneWidget);
      expect(storage.downloadCalls, 0);
      await tester.pump(const Duration(seconds: 10));
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          "Couldn't download the skins. Check your internet connection and try again.",
        ),
        findsOneWidget,
      );
      expect(find.text('Retry').hitTestable(), findsOneWidget);
      expect(storage.downloadCalls, 1);
      storage.downloadError = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(storage.downloadCalls, 2);
      expect(updater.checkCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows device management entry', (tester) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(tester, calls, macos: false);

      expect(find.text('Devices'), findsOneWidget);
    });

    testWidgets('macOS manual check delegates to Sparkle without a Snackbar', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(tester, calls, macos: true);

      await tester.tap(find.text('Check for updates'));
      await tester.pumpAndSettle();

      expect(calls.where((c) => c.method == 'checkForUpdates'), hasLength(1));
      expect(find.text('Checking for updates...'), findsNothing);
      expect(find.text('You are on the latest version'), findsNothing);
    });

    testWidgets('macOS automatic-check toggle calls setAutomaticChecks', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(tester, calls, macos: true);

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic update checks'),
      );
      await tester.pumpAndSettle();

      expect(
        calls.where((c) => c.method == 'setAutomaticChecks'),
        hasLength(1),
      );
      expect(
        (calls.lastWhere((c) => c.method == 'setAutomaticChecks').arguments
            as Map)['enabled'],
        isFalse,
      );
    });

    testWidgets('macOS channel change calls setChannel', (tester) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(tester, calls, macos: true);

      await tester.tap(find.text('Update channel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Beta'));
      await tester.pumpAndSettle();

      expect(calls.where((c) => c.method == 'setChannel'), hasLength(1));
      expect(
        (calls.lastWhere((c) => c.method == 'setChannel').arguments
            as Map)['channel'],
        'beta',
      );
    });

    testWidgets('macOS toggle after initialization drives Sparkle and the Dart '
        'skin scheduler', (tester) async {
      final calls = <MethodCall>[];
      final (_, updater) = await _pumpSettingsView(
        tester,
        calls,
        macos: true,
        initializeService: true,
      );
      final storage =
          tester.widget<SettingsView>(find.byType(SettingsView)).webUIStorage!
              as _OfflineContentStorage;

      expect(storage.downloadCalls, 1);
      expect(updater.checkCalls, 1);

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic update checks'),
      );
      await tester.pump();
      expect(
        (calls.lastWhere((c) => c.method == 'setAutomaticChecks').arguments
            as Map)['enabled'],
        isFalse,
      );
      await tester.pump(const Duration(hours: 13));
      expect(updater.checkCalls, 1);

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic update checks'),
      );
      await tester.pump();
      expect(
        (calls.lastWhere((c) => c.method == 'setAutomaticChecks').arguments
            as Map)['enabled'],
        isTrue,
      );
      expect(updater.checkCalls, 1);
      await tester.pump(const Duration(hours: 13));
      expect(updater.checkCalls, 2);

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic update checks'),
      );
      await tester.pump(const Duration(hours: 13));
      expect(updater.checkCalls, 2);
    });

    testWidgets(
      'macOS manual check with Sparkle unavailable shows the manual-download '
      'dialog instead of a false latest-version claim',
      (tester) async {
        final calls = <MethodCall>[];
        final (_, updater) = await _pumpSettingsView(
          tester,
          calls,
          macos: true,
          sparkleConfigureFails: true,
          serviceIsMacOS: true,
        );

        await tester.tap(find.text('Check for updates'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(calls.where((c) => c.method == 'checkForUpdates'), isEmpty);
        expect(updater.checkCalls, 0);

        expect(find.text('Checking for updates...'), findsNothing);
        expect(find.text('You are on the latest version'), findsNothing);
        expect(find.text('Auto-update unavailable'), findsOneWidget);
        expect(find.text('Open Releases'), findsOneWidget);
      },
    );

    testWidgets(
      'macOS manual check shows failure feedback when Sparkle throws',
      (tester) async {
        final calls = <MethodCall>[];
        await _pumpSettingsView(
          tester,
          calls,
          macos: true,
          sparkleCheckThrows: true,
        );

        await tester.tap(find.text('Check for updates'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(calls.where((c) => c.method == 'checkForUpdates'), hasLength(1));
        expect(
          find.textContaining("Couldn't check for app updates"),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 4));
        await tester.pump(const Duration(milliseconds: 300));
      },
    );

    testWidgets('macOS toggle still updates the Dart scheduler when Sparkle '
        'configure failed', (tester) async {
      final calls = <MethodCall>[];
      final (_, updater) = await _pumpSettingsView(
        tester,
        calls,
        macos: true,
        sparkleConfigureFails: true,
      );

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic update checks'),
      );
      await tester.pump();
      expect(updater.checkCalls, 0);

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic update checks'),
      );
      await tester.pump();
      expect(updater.checkCalls, 1);

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic update checks'),
      );
      await tester.pump();

      expect(calls.where((c) => c.method == 'setAutomaticChecks'), isEmpty);
    });

    testWidgets('externally managed builds hide application update controls', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(
        tester,
        calls,
        macos: false,
        externallyManaged: true,
      );

      expect(find.text('Update channel'), findsNothing);
      expect(find.text('Check for updates'), findsNothing);
      expect(find.text('Automatic skin and plugin updates'), findsOneWidget);
      expect(
        find.text('Check for skin and plugin updates every 12 hours'),
        findsOneWidget,
      );
    });

    testWidgets('externally managed macOS hides application update controls '
        'even when Sparkle is available', (tester) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(
        tester,
        calls,
        macos: true,
        externallyManaged: true,
      );

      expect(find.text('Update channel'), findsNothing);
      expect(find.text('Check for updates'), findsNothing);
      expect(find.text('Automatic skin and plugin updates'), findsOneWidget);
      expect(
        find.text('Check for skin and plugin updates every 12 hours'),
        findsOneWidget,
      );
      expect(calls.where((c) => c.method == 'checkForUpdates'), isEmpty);
    });

    testWidgets('externally managed macOS content toggle does not drive '
        'Sparkle even when Sparkle is available', (tester) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(
        tester,
        calls,
        macos: true,
        externallyManaged: true,
      );

      await tester.tap(
        find.widgetWithText(ShadSwitch, 'Automatic skin and plugin updates'),
      );
      await tester.pumpAndSettle();

      expect(calls.where((c) => c.method == 'setAutomaticChecks'), isEmpty);
      expect(calls.where((c) => c.method == 'setChannel'), isEmpty);
    });

    testWidgets('non-macOS manual check keeps the existing Snackbar flow', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      await _pumpSettingsView(tester, calls, macos: false);

      await tester.tap(find.text('Check for updates'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Checking for updates...'), findsOneWidget);

      expect(calls.where((c) => c.method == 'checkForUpdates'), isEmpty);

      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('You are on the latest version'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets(
      'connection failures keep friendly Retry after rate-limit integration',
      (tester) async {
        final (_, updater) = await _pumpSettingsView(tester, [], macos: false);
        updater.checkError = const SocketException('private host lookup');
        await tester.tap(find.text('Check for updates'));
        await tester.pump();
        for (var i = 0; i < 20 && find.text('Retry').evaluate().isEmpty; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(
          find.text(
            "Couldn't check for app updates. Check your internet connection and try again.",
          ),
          findsOneWidget,
        );
        await tester.pumpAndSettle();
        updater.checkError = null;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(updater.checkCalls, 2);
        expect(
          find.textContaining("Couldn't check for app updates"),
          findsNothing,
        );
      },
    );

    testWidgets('rate-limited manual check offers the releases page', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      final (_, updater) = await _pumpSettingsView(tester, calls, macos: false);
      updater.checkError = UpdateCheckException(
        'GitHub rejected releases request (HTTP 403)',
        rateLimited: true,
        resetAt: DateTime.utc(2030, 1, 1, 12),
      );

      await tester.tap(find.text('Check for updates'));
      await tester.pump();
      for (
        var i = 0;
        i < 20 && find.text('Open releases').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(seconds: 1));
      }

      expect(find.textContaining('GitHub rate limit reached'), findsOneWidget);
      expect(find.textContaining('Update checks resume at'), findsOneWidget);
      expect(find.text('Open releases'), findsOneWidget);

      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(milliseconds: 300));
    });
  });
}
