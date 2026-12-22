import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';

import '../helpers/dial_harness.dart';

Future<void> _leave(WidgetTester tester) => tester.pumpWidget(const SizedBox());

void main() {
  testWidgets('the shell builds once per phase change during a shot', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester, connectScale: true);
    var builds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is TabletShellView) builds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    var grams = 0.0;
    Future<int> phase(MachineSubstate substate, int samples) async {
      final before = builds;
      for (var i = 0; i < samples; i++) {
        dial.scale.emitWeight(grams += 0.1, weightFlow: 1.8);
        dial.machine.emitWaterLevels(
          De1WaterLevels(currentLevel: 40 - grams / 4, refillLevel: 5),
        );
        dial.publishShot('counted');
        await dial.emit(
          tester,
          MachineState.espresso,
          substate,
          pressure: 6 + i / 50,
          flow: 2,
        );
        await dial.advance(tester, const Duration(milliseconds: 100));
      }
      return builds - before;
    }

    expect(await phase(MachineSubstate.preparingForShot, 30), 1);
    expect(await phase(MachineSubstate.preinfusion, 80), 1);
    expect(await phase(MachineSubstate.pouring, 200), 1);
    expect(await phase(MachineSubstate.pouringDone, 20), 1);
    expect(dialText(tester, 'dial-live-value'), isNot('0.0 g'));
    debugOnRebuildDirtyWidget = null;
    await _leave(tester);
  });

  testWidgets('espresso shows phases, numbers and a truthful goal', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester, connectScale: true);
    await dial.emit(
      tester,
      MachineState.espresso,
      MachineSubstate.preparingForShot,
    );
    expect(dialText(tester, 'dial-topic'), 'Getting ready');
    expect(dialKey('live-skip'), findsNothing);
    expect(dialText(tester, 'live-goal'), 'Auto-stop at 36 g');

    dial.scale.emitWeight(24.6, weightFlow: 1.9);
    await dial.emit(
      tester,
      MachineState.espresso,
      MachineSubstate.pouring,
      pressure: 8.94,
      flow: 2.1,
    );
    await dial.advance(tester, const Duration(milliseconds: 200));
    expect(dialText(tester, 'dial-topic'), 'Pouring');
    expect(dialText(tester, 'live-pressure'), '8.9');
    expect(dialText(tester, 'live-flow'), '2.1');
    expect(dialText(tester, 'live-temperature'), '90.0');
    expect(dialText(tester, 'live-weight-flow'), '1.9');
    expect(dialText(tester, 'dial-live-value'), '24.6 g');
    expect(dialKey('live-skip'), findsOneWidget);

    dial.publishShot('lost', scaleLost: true);
    await dial.settle(tester);
    expect(dialText(tester, 'live-goal'), 'No scale: stops with the recipe');
    await _leave(tester);
  });

  testWidgets('without a scale the weight number is absent', (tester) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await dial.emit(tester, MachineState.espresso, MachineSubstate.pouring);
    expect(dialKey('live-weight-flow'), findsNothing);
    expect(dialText(tester, 'live-goal'), 'No scale: stops with the recipe');
    await _leave(tester);
  });

  testWidgets('full gateway mode does not promise an auto-stop', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.settings.updateGatewayMode(GatewayMode.full);
    await dial.pump(tester, connectScale: true);
    await dial.emit(tester, MachineState.espresso, MachineSubstate.pouring);
    expect(dialText(tester, 'live-goal'), 'Stops with the recipe');
    await _leave(tester);
  });

  testWidgets('steam can add 10 s and names its paused and purge stages', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    final saved = dial.current.steamSettings.duration;
    await dial.emit(tester, MachineState.steam, MachineSubstate.pouring);
    expect(dialText(tester, 'dial-topic'), 'Steaming');
    await dial.advance(tester, const Duration(milliseconds: 200));
    expect(dialText(tester, 'live-temperature'), '148.0');

    await tapKey(tester, 'live-extend');
    await dial.advance(tester, const Duration(milliseconds: 200));
    expect(dial.de1.steamExtensions, [10]);
    expect(dialText(tester, 'dial-live-value'), '60 s left');
    expect(dial.current.steamSettings.duration, saved);

    dial.de1.failExtension = true;
    await tapKey(tester, 'live-extend');
    expect(
      dialText(tester, 'live-goal'),
      'The machine did not add time. Try again.',
    );

    await dial.emit(tester, MachineState.steam, MachineSubstate.pausedSteam);
    expect(dialText(tester, 'dial-topic'), 'Paused');
    expect(dialKey('live-extend'), findsNothing);
    await dial.emit(tester, MachineState.steam, MachineSubstate.puffing);
    expect(dialText(tester, 'dial-topic'), 'Purging');
    await _leave(tester);
  });

  testWidgets('a yield changed mid-shot moves the live target', (tester) async {
    final dial = DialHarness();
    await dial.pump(tester, connectScale: true);
    dial.scale.emitWeight(20);
    await dial.emit(tester, MachineState.espresso, MachineSubstate.pouring);
    dial.workflow.updateWorkflow(
      context: dial.current.context!.copyWith(targetYield: 40),
    );
    await dial.settle(tester);
    expect(dialText(tester, 'live-goal'), 'Auto-stop at 40 g');
    await _leave(tester);
  });

  testWidgets('an aborted shot offers no review', (tester) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await dial.emit(
      tester,
      MachineState.espresso,
      MachineSubstate.preparingForShot,
    );
    dial.publishShot(
      'aborted',
      decision: const ShotDecision(
        kind: ShotDecisionKind.abort,
        reason: ShotDecisionReason.noScale,
      ),
    );
    await dial.settle(tester);
    await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
    expect(dialKey('shot-summary-view'), findsOneWidget);
    expect(dialKey('shot-review'), findsNothing);
    await _leave(tester);
  });

  for (final (style, title) in [
    ('multi-word', 'The Extraordinarily Long Seasonal Recipe ' * 3),
    ('unbroken', 'Unbroken${'X' * 112}'),
  ]) {
    testWidgets('$style names fit every live mode and finish', (tester) async {
      final dial = DialHarness(machineName: title);
      dial.workflow.updateWorkflow(
        profile: dial.current.profile.copyWith(title: title),
      );
      await dial.pump(tester, connectScale: true);
      dial.scale.emitWeight(-1234.5, weightFlow: -12.3);
      for (final finish in DialFinish.values) {
        await dial.settings.setDialThemeFinish(finish.wireName);
        for (final (state, substate) in [
          (MachineState.espresso, MachineSubstate.preparingForShot),
          (MachineState.espresso, MachineSubstate.pouring),
          (MachineState.steam, MachineSubstate.pouring),
          (MachineState.hotWater, MachineSubstate.pouring),
          (MachineState.flush, MachineSubstate.pouring),
        ]) {
          final screen = '${finish.label} ${state.name} ${substate.name}';
          await dial.emit(tester, state, substate, pressure: 12.5, flow: 10.5);
          await dial.advance(tester, const Duration(milliseconds: 400));
          expect(tester.takeException(), isNull, reason: screen);
          expect(dialKey('live-brew-view'), findsOneWidget, reason: screen);
          for (final type in const [BackdropFilter, Opacity, ShaderMask]) {
            expect(
              find.descendant(
                of: dialKey('live-brew-view'),
                matching: find.byType(type),
              ),
              findsNothing,
              reason: '$screen: $type',
            );
          }
          expectTouchTargets(tester, screen);
        }
      }
      await _leave(tester);
    });
  }

  for (final state in [
    MachineState.flush,
    MachineState.steam,
    MachineState.hotWater,
  ]) {
    testWidgets(
      'finishing ${state.name} returns straight to Home without a summary',
      (tester) async {
        final dial = DialHarness();
        await dial.pump(tester);
        await dial.emit(tester, state, MachineSubstate.pouring);
        expect(dialKey('live-brew-view'), findsOneWidget);

        await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
        expect(dialKey('shot-summary-view'), findsNothing);
        expect(dialKey('home-flush'), findsOneWidget);
        await _leave(tester);
      },
    );
  }
}
