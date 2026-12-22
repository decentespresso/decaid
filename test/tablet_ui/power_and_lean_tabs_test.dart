import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/battery_controller.dart';
import 'package:reaprime/src/controllers/charging_logic.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/models/wake_schedule.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/plugins_settings_view.dart';
import 'package:reaprime/src/settings/scale_power_mode.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/panels/system_tab.dart';

import '../helpers/dial_harness.dart';

class _Battery implements BatteryController {
  final states = StreamController<ChargingState>.broadcast();

  void report(int percent, {required bool usb, bool emergency = false}) =>
      states.add(
        ChargingState(
          mode: ChargingMode.balanced,
          nightModeEnabled: false,
          currentPhase: NightPhase.inactive,
          batteryPercent: percent,
          usbChargerOn: usb,
          isEmergency: emergency,
        ),
      );

  @override
  Stream<ChargingState> get chargingState => states.stream;

  @override
  ChargingState? get currentChargingState => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Presence implements PresenceController {
  @override
  DateTime? keepAwakeUntil;

  @override
  int heartbeat() => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Plugins implements PluginLoaderService {
  final Map<String, Map<String, dynamic>> installed;
  final loaded = <String>{};
  final broken = <String>{};
  final initializedWith = <Set<String>>[];

  _Plugins(this.installed);

  @override
  PluginManifest? getPluginManifest(String pluginId) =>
      installed.containsKey(pluginId)
      ? PluginManifest.fromJson({
          'id': pluginId,
          'author': 'Test',
          'name': pluginId,
          'description': '',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': <String>[],
          'settings': <String, dynamic>{},
          'api': <Object>[],
        })
      : null;

  @override
  Future<Map<String, dynamic>> pluginSettings(String pluginId) async =>
      installed[pluginId]!;

  @override
  bool isPluginLoaded(String pluginId) => loaded.contains(pluginId);

  @override
  Future<void> initializeSelected(Set<String> ids) async =>
      initializedWith.add(ids);

  @override
  Future<void> applySelection(String pluginId, {required bool selected}) async {
    if (!selected) {
      loaded.remove(pluginId);
    } else if (!broken.contains(pluginId)) {
      loaded.add(pluginId);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _openTab(WidgetTester tester, String tab) async {
  await tapKey(tester, 'home-settings');
  await tapKey(tester, 'settings-tab-$tab');
}

Future<void> _tapVisible(WidgetTester tester, String key) async {
  await tester.ensureVisible(dialKey(key));
  await tester.pump();
  await tapKey(tester, key);
}

void _expectClean(WidgetTester tester, String screen) {
  expect(tester.takeException(), isNull, reason: screen);
  expect(find.byType(BackdropFilter), findsNothing, reason: screen);
  expectTouchTargets(tester, screen);
}

void main() {
  group('Power & schedule', () {
    testWidgets('sleep when idle writes the timeout and the switch', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await _openTab(tester, 'power');
      expect(dialText(tester, 'power-sleep-value'), '30 min');
      await tapKey(tester, 'power-sleep-plus');
      expect(dial.settings.sleepTimeoutMinutes, 35);

      await dial.settings.setSleepTimeoutMinutes(5);
      await tester.pump();
      await tapKey(tester, 'power-sleep-minus');
      expect(dial.settings.sleepTimeoutMinutes, 0);
      expect(dialText(tester, 'power-sleep-value'), 'Never');

      await tapKey(tester, 'power-sleep-enabled');
      expect(dial.settings.userPresenceEnabled, isFalse);
      expect(dialKey('power-sleep-value'), findsNothing);
      expect(dialKey('power-add-wake'), findsOneWidget);
      _expectClean(tester, 'Power');
    });

    testWidgets('a wake time is added, edited, switched off and removed', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await _openTab(tester, 'power');
      await _tapVisible(tester, 'power-add-wake');
      WakeSchedule saved() =>
          WakeSchedule.deserializeList(dial.settings.wakeSchedules).single;
      final id = saved().id;
      expect(saved().daysOfWeek, {1, 2, 3, 4, 5});
      expect(dialText(tester, 'wake-$id-time'), '7:00 AM');

      await _tapVisible(tester, 'wake-$id-clock-minus');
      expect((saved().hour, saved().minute), (6, 55));
      await _tapVisible(tester, 'wake-$id-day-6');
      await _tapVisible(tester, 'wake-$id-day-7');
      expect(saved().daysOfWeek, isEmpty);
      expect(dialText(tester, 'wake-$id-days'), 'Every day');
      for (var day = 1; day <= 7; day++) {
        await _tapVisible(tester, 'wake-$id-day-$day');
      }
      expect(saved().daysOfWeek, {7});

      await _tapVisible(tester, 'wake-$id-stay-plus');
      expect(saved().keepAwakeFor, 15);
      expect(dialText(tester, 'wake-$id-days'), 'Sun · stay on 15 min');
      _expectClean(tester, 'Wake time editor');
      await _tapVisible(tester, 'wake-$id-stay-minus');
      expect(saved().keepAwakeFor, isNull);

      await _tapVisible(tester, 'wake-$id-enabled');
      expect(saved().enabled, isFalse);
      await _tapVisible(tester, 'wake-$id-remove');
      expect(dial.settings.wakeSchedules, '[]');
    });

    testWidgets('wake times wrap at midnight and show staying awake', (
      tester,
    ) async {
      final presence = _Presence()
        ..keepAwakeUntil = DateTime(2026, 12, 21, 8, 30);
      final dial = DialHarness(presence: presence);
      final schedule = WakeSchedule.create(hour: 0, minute: 0);
      await dial.settings.setWakeSchedules(
        WakeSchedule.serializeList([schedule]),
      );
      await dial.pump(tester);
      await _openTab(tester, 'power');
      expect(find.text('Staying awake until 8:30 AM'), findsOneWidget);
      await _tapVisible(tester, 'wake-${schedule.id}-open');
      await _tapVisible(tester, 'wake-${schedule.id}-clock-minus');
      expect(dialText(tester, 'wake-${schedule.id}-time'), '11:55 PM');
    });

    testWidgets('charging modes, overnight charging and battery status', (
      tester,
    ) async {
      final battery = _Battery();
      addTearDown(battery.states.close);
      final dial = DialHarness(battery: battery);
      await dial.pump(tester);
      await _openTab(tester, 'power');
      expect(
        dialText(tester, 'power-battery-status'),
        'Waiting for the machine',
      );
      battery.report(62, usb: false);
      await dial.settle(tester);
      expect(dialText(tester, 'power-battery-status'), '62% · USB power off');
      battery.report(14, usb: true, emergency: true);
      await dial.settle(tester);
      expect(
        dialText(tester, 'power-battery-status'),
        '14% · charging, battery is low',
      );

      expect(dialKey('power-overnight'), findsNothing);
      for (final mode in ChargingMode.values.reversed) {
        await _tapVisible(tester, 'power-charging-${mode.name}');
        expect(dial.settings.chargingMode, mode);
      }
      expect(find.textContaining('resumes at 15%'), findsOneWidget);

      await _tapVisible(tester, 'power-charging-longevity');
      await _tapVisible(tester, 'power-overnight');
      expect(dial.settings.nightModeEnabled, isTrue);
      expect(dialKey('power-overnight-warning'), findsNothing);
      for (var i = 0; i < 5; i++) {
        await _tapVisible(tester, 'power-morning-plus');
      }
      expect(dial.settings.nightModeMorningTime, 8 * 60 + 15);
      expect(dialKey('power-overnight-warning'), findsOneWidget);
      await _tapVisible(tester, 'power-bedtime-plus');
      expect(dial.settings.nightModeSleepTime, 22 * 60 + 15);
      expect(dialKey('power-overnight-warning'), findsNothing);
      _expectClean(tester, 'Battery');
    });

    testWidgets('the scale follows the chosen power mode', (tester) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await _openTab(tester, 'power');
      for (final mode in ScalePowerMode.values) {
        await _tapVisible(tester, 'power-scale-${mode.name}');
        expect(dial.settings.scalePowerMode, mode);
      }
    });

    testWidgets('choices are as wide as their label', (tester) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await _openTab(tester, 'power');
      await tester.ensureVisible(dialKey('power-scale-disconnect'));
      await tester.pump();
      expect(
        tester.getSize(dialKey('power-scale-disabled')).width,
        lessThan(300),
      );
    });

    testWidgets('renders in every finish', (tester) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await _openTab(tester, 'power');
      await _tapVisible(tester, 'power-add-wake');
      for (final finish in DialFinish.values) {
        await dial.settings.setDialThemeFinish(finish.wireName);
        await tester.pump();
        _expectClean(tester, finish.wireName);
      }
    });
  });

  group('Lean Mode plugins', () {
    const signedOut = {
      'Username': '',
      'Password': {'isSet': false},
    };

    testWidgets('lists all three and marks absent bundles as not installed', (
      tester,
    ) async {
      final plugins = _Plugins({'visualizer.reaplugin': signedOut});
      final dial = DialHarness(plugins: plugins);
      await dial.pump(tester);
      await _openTab(tester, 'system');
      expect(dialKey('lean-plugins'), findsNothing);
      await dial.settings.setLeanModeEnabled(true);
      await dial.settle(tester);
      await dial.settle(tester);

      for (final plugin in LeanModePlugin.values) {
        expect(dialKey('lean-plugin-${plugin.name}'), findsOneWidget);
      }
      expect(find.text('Not installed'), findsNWidgets(2));
      expect(find.text('Needs sign-in'), findsOneWidget);
      expect(dialKey('lean-plugin-shotUpload-switch'), findsNothing);
      _expectClean(tester, 'System');
    });

    testWidgets('switching a plugin saves it and starts it at once', (
      tester,
    ) async {
      final plugins = _Plugins({
        'visualizer.reaplugin': {
          'Password': {'isSet': true},
        },
        'shot-upload.reaplugin': <String, dynamic>{},
      })..broken.add('shot-upload.reaplugin');
      final dial = DialHarness(plugins: plugins);
      await dial.settings.setLeanModeEnabled(true);
      await dial.pump(tester);
      await _openTab(tester, 'system');
      expect(find.text('Ready'), findsNWidgets(2));

      await tapKey(tester, 'lean-plugin-visualizer-switch');
      expect(dial.settings.leanModePluginIds, {'visualizer.reaplugin'});
      expect(plugins.loaded, {'visualizer.reaplugin'});
      expect(find.text('Running'), findsOneWidget);

      await tapKey(tester, 'lean-plugin-shotUpload-switch');
      expect(find.text('Not running'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);

      await tapKey(tester, 'lean-plugin-visualizer-switch');
      expect(dial.settings.leanModePluginIds, {'shot-upload.reaplugin'});
      expect(plugins.loaded, isEmpty);
    });

    testWidgets('Set up opens the plugin settings without loading the rest', (
      tester,
    ) async {
      final plugins = _Plugins({'visualizer.reaplugin': signedOut});
      final dial = DialHarness(plugins: plugins);
      await dial.settings.setLeanModeEnabled(true);
      await dial.pump(tester);
      await _openTab(tester, 'system');
      await tapKey(tester, 'lean-plugin-visualizer-setup');
      await tester.pumpAndSettle();
      expect(dial.openedRoutes, [PluginsSettingsView.routeName]);
      expect(plugins.initializedWith, [<String>{}]);
    });
  });
}
