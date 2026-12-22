import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/maintenance_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_panel.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';

import '../helpers/dial_harness.dart';

const String _long =
    'The Extraordinarily Long Seasonal Ethiopian Yirgacheffe Washed '
    'Anaerobic Natural Blooming Lever Declining Pressure Machine';

Future<void> _openMachineTab(WidgetTester tester, DialHarness dial) async {
  dial.machine.emitWaterLevels(
    De1WaterLevels(currentLevel: 30, refillLevel: 5),
  );
  await dial.settle(tester);
  await tapKey(tester, 'home-settings');
}

Future<void> _prepare(WidgetTester tester, MaintenanceAction action) async {
  await tester.ensureVisible(dialKey('maintenance-${action.name}'));
  await tester.pump();
  await tapKey(tester, 'maintenance-${action.name}');
  expect(dialKey('maintenance-prepare'), findsOneWidget);
}

Future<void> _tickAll(WidgetTester tester) async {
  for (var i = 0; dialKey('maintenance-step-$i').evaluate().isNotEmpty; i++) {
    await tapKey(tester, 'maintenance-step-$i');
  }
}

Future<void> _hold(WidgetTester tester, Duration duration) async {
  final gesture = await tester.startGesture(
    tester.getCenter(dialKey('maintenance-start')),
  );
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump(duration);
  await tester.pump();
  await gesture.up();
  await tester.pump();
  await tester.pump();
}

Future<void> _start(WidgetTester tester, MaintenanceAction action) async {
  await _prepare(tester, action);
  if (action == MaintenanceAction.descale ||
      action == MaintenanceAction.transport) {
    await _tickAll(tester);
    await _hold(tester, const Duration(milliseconds: 1600));
  } else {
    await tapKey(tester, 'maintenance-start');
  }
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pump();
  await tester.pump();
}

Future<void> _leave(WidgetTester tester) => tester.pumpWidget(const SizedBox());

void _expectCleanScreen(WidgetTester tester, String screen) {
  expect(tester.takeException(), isNull, reason: screen);
  expect(find.byType(BackdropFilter), findsNothing, reason: screen);
  expectTouchTargets(tester, screen);
}

void main() {
  testWidgets('settings opens on Machine and nine tabs fit without scrolling', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await _openMachineTab(tester, dial);

    expect(dialKey('settings-content-machine'), findsOneWidget);
    expect(find.text('DE1XL · firmware 1 · group head controller'), findsOne);
    expect(SettingsTab.values, hasLength(9));
    for (final tab in SettingsTab.values) {
      final rect = tester.getRect(dialKey('settings-tab-${tab.name}'));
      expect(rect.bottom, lessThanOrEqualTo(601 - 22), reason: tab.name);
    }
    for (final action in MaintenanceAction.values) {
      expect(dialKey('maintenance-${action.name}'), findsOneWidget);
    }
    _expectCleanScreen(tester, 'Machine tab');
  });

  testWidgets('Start is disabled with a reason until the machine is idle', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await _openMachineTab(tester, dial);
    await dial.emit(tester, MachineState.sleeping, MachineSubstate.idle);
    expect(find.text('Wake the machine first'), findsOneWidget);
    await tapKey(tester, 'maintenance-clean');
    expect(dialKey('maintenance-prepare'), findsNothing);

    await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
    expect(dialKey('maintenance-block'), findsNothing);
    await _prepare(tester, MaintenanceAction.clean);
    await dial.emit(tester, MachineState.sleeping, MachineSubstate.idle);
    expect(dialText(tester, 'maintenance-hint'), 'Wake the machine first');
    await tapKey(tester, 'maintenance-start');
    expect(dial.de1.requested, isEmpty);
  });

  for (final action in [
    MaintenanceAction.clean,
    MaintenanceAction.steamRinse,
  ]) {
    testWidgets('${action.name} starts with one tap and shows progress', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await _openMachineTab(tester, dial);
      await _start(tester, action);
      expect(dial.de1.requested, [action.machineState]);
      expect(dialText(tester, 'maintenance-headline'), 'Starting');
      _expectCleanScreen(tester, 'Waiting');

      await dial.advance(tester, const Duration(seconds: 6));
      expect(dialText(tester, 'maintenance-headline'), 'Not started');
      expect(
        dialText(tester, 'maintenance-message'),
        contains('If a light is showing on the group head'),
      );

      await dial.emit(
        tester,
        action.machineState,
        MachineSubstate.cleaningSteam,
      );
      expect(dialText(tester, 'dial-topic'), 'Steam path');
      for (var i = 0; i < 65; i++) {
        await dial.advance(tester, const Duration(seconds: 1));
      }
      expect(dialText(tester, 'dial-live-value'), '1:05');
      expect(dialKey('maintenance-step-label'), findsNothing);
      _expectCleanScreen(tester, 'Running');

      await tapKey(tester, 'dial-stop');
      expect(dial.de1.requested.last, MachineState.idle);
      await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
      expect(dialText(tester, 'maintenance-headline'), 'Stopped');
      _expectCleanScreen(tester, 'Result');
      await tapKey(tester, 'maintenance-done');
      expect(dialKey('settings-content-machine'), findsOneWidget);
    });
  }

  for (final action in [
    MaintenanceAction.descale,
    MaintenanceAction.transport,
  ]) {
    testWidgets('${action.name} needs every step ticked and a full hold', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await _openMachineTab(tester, dial);
      await _prepare(tester, action);
      _expectCleanScreen(tester, 'Prepare');

      await _hold(tester, const Duration(seconds: 2));
      expect(dial.de1.requested, isEmpty);
      expect(
        dialText(tester, 'maintenance-hint'),
        'Tick every step to continue',
      );

      await _tickAll(tester);
      await tapKey(tester, 'maintenance-start');
      await _hold(tester, const Duration(milliseconds: 1000));
      expect(dial.de1.requested, isEmpty);

      await _hold(tester, const Duration(milliseconds: 1600));
      await tester.pump();
      expect(dial.de1.requested, [action.machineState]);
      await dial.emit(tester, action.machineState, MachineSubstate.idle);
      expect(dialKey('maintenance-running'), findsOneWidget);
      await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
      expect(dialText(tester, 'maintenance-headline'), 'Done');
    });
  }

  testWidgets('backflush asks for the group head and shows its percentage', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    final recipe = dial.current.profile;
    await _openMachineTab(tester, dial);
    await _start(tester, MaintenanceAction.backflush);

    expect(dial.de1.requested, isEmpty);
    expect(
      dialText(tester, 'maintenance-message'),
      'Press Espresso on the group head to begin.',
    );
    expect(dial.current.profile.beverageType, BeverageType.cleaning);
    expect(dial.current.context!.targetYield, 0);

    await dial.emit(
      tester,
      MachineState.espresso,
      MachineSubstate.preparingForShot,
    );
    expect(dialKey('live-brew-view'), findsNothing);
    expect(dialText(tester, 'dial-topic'), 'Heating');
    await dial.emit(tester, MachineState.espresso, MachineSubstate.pouring);
    await dial.advance(tester, const Duration(seconds: 70));
    expect(dialText(tester, 'dial-live-value'), '50%');
    expect(dialText(tester, 'maintenance-step-label'), 'Step 1 of 9');
    _expectCleanScreen(tester, 'Backflush running');

    await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
    expect(dialText(tester, 'maintenance-headline'), 'Done');
    expect(dial.current.profile, recipe);
    expect(dial.current.context!.targetYield, 36);
    expect(dial.machine.profiles.last, recipe);
    expect(dialKey('shot-summary-view'), findsNothing);
  });

  testWidgets('backflush starts directly without a group head controller', (
    tester,
  ) async {
    final dial = DialHarness(groupHeadController: false);
    await dial.pump(tester);
    await _openMachineTab(tester, dial);
    await _start(tester, MaintenanceAction.backflush);
    expect(dial.de1.requested, [MachineState.espresso]);
    await tapKey(tester, 'maintenance-cancel');
    expect(dial.current.profile.beverageType, isNot(BeverageType.cleaning));
  });

  testWidgets('steaming while a backflush waits returns to the instruction', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await _openMachineTab(tester, dial);
    await _start(tester, MaintenanceAction.backflush);
    await dial.emit(tester, MachineState.steam, MachineSubstate.pouring);
    expect(dialKey('live-brew-view'), findsOneWidget);
    await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
    expect(dialKey('maintenance-waiting'), findsOneWidget);
    await _leave(tester);
  });

  testWidgets('a lost connection warns before touching the group', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await _openMachineTab(tester, dial);
    await _start(tester, MaintenanceAction.clean);
    await dial.emit(tester, MachineState.cleaning, MachineSubstate.idle);
    dial.de1.connected = null;
    dial.de1.de1Subject.add(null);
    await dial.settle(tester);
    expect(
      dialText(tester, 'maintenance-message'),
      contains('Check it before touching the group'),
    );
    await tapKey(tester, 'maintenance-cancel');
    expect(dialKey('maintenance-result'), findsOneWidget);
  });

  testWidgets('a recipe that did not reach the machine can be sent again', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await _openMachineTab(tester, dial);
    await _start(tester, MaintenanceAction.clean);
    await dial.emit(tester, MachineState.cleaning, MachineSubstate.idle);
    dial.machine.failProfiles = true;
    await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
    expect(dialKey('maintenance-recipe-warning'), findsOneWidget);
    dial.machine.failProfiles = false;
    await tapKey(tester, 'maintenance-resend');
    expect(dialKey('maintenance-recipe-warning'), findsNothing);
    expect(dial.machine.profiles, [dial.current.profile]);
  });

  testWidgets('the photo frame stays off during maintenance', (tester) async {
    final dial = DialHarness();
    await dial.pump(tester, idleTimeout: const Duration(seconds: 30));
    await dial.emit(tester, MachineState.descaling, MachineSubstate.idle);
    expect(dialKey('maintenance-running'), findsOneWidget);
    await dial.advance(tester, const Duration(minutes: 5));
    expect(dialKey('ambient-photo-frame'), findsNothing);
    await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
    await dial.advance(tester, const Duration(seconds: 31));
    expect(dialKey('ambient-photo-frame'), findsOneWidget);
    await _leave(tester);
  });

  testWidgets('an interrupted backflush is restored when the Dial opens', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    final recipe = dial.current.profile;
    await _openMachineTab(tester, dial);
    await _start(tester, MaintenanceAction.backflush);
    await _leave(tester);
    expect(dial.current.profile.beverageType, BeverageType.cleaning);

    await dial.pump(tester);
    expect(dial.current.profile, recipe);
    expect(find.byType(TabletShellView), findsOneWidget);
    expect(dialKey('maintenance-waiting'), findsNothing);
  });

  testWidgets('the refill warning saves and rolls back on failure', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await _openMachineTab(tester, dial);
    await tester.ensureVisible(dialKey('machine-refill-plus'));
    await tester.pump();
    await tapKey(tester, 'machine-refill-plus');
    expect(dialText(tester, 'machine-refill-value'), '6 mm');
    await dial.advance(tester, const Duration(milliseconds: 500));
    await dial.settle(tester);
    expect(dial.machine.refillLevels, [6]);
  });

  testWidgets('a 120-character machine name never overflows', (tester) async {
    expect(_long.length, inInclusiveRange(110, 130));
    final dial = DialHarness(machineName: _long);
    await dial.pump(tester);
    await _openMachineTab(tester, dial);
    _expectCleanScreen(tester, 'Machine tab');
    for (final action in MaintenanceAction.values) {
      await _prepare(tester, action);
      _expectCleanScreen(tester, '${action.name} prepare');
      await tapKey(tester, 'dial-panel-back');
    }
  });
}
