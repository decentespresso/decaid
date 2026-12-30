import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/launcher/widgets/status_bar.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_scale_controller.dart';
import '../helpers/test_de1.dart';

class _TestBengle extends TestDe1 implements BengleInterface {
  _TestBengle() : super(name: 'Bengle');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late DeviceController deviceController;
  late MockDe1Controller de1Controller;
  late MockScaleController scaleController;

  setUp(() {
    deviceController = DeviceController([]);
    de1Controller = MockDe1Controller(controller: deviceController);
    scaleController = MockScaleController();
  });

  tearDown(() async {
    await de1Controller.dispose();
    scaleController.dispose();
    deviceController.dispose();
    await de1Controller.de1Subject.close();
    await scaleController.connectionStateSubject.close();
  });

  Future<void> pumpStatusBar(WidgetTester tester, TestDe1 machine) async {
    de1Controller.de1Subject.add(machine);
    await tester.pumpWidget(
      ShadApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: StatusBar(
            de1Controller: de1Controller,
            scaleController: scaleController,
            webUIService: WebUIService(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  void expectChip(WidgetTester tester, String label, Color color) {
    final text = find.text(label);
    expect(text, findsOneWidget);
    expect(tester.widget<Text>(text).style?.color, color);
  }

  for (final (substate, label, color) in [
    (MachineSubstate.pumpZeroing, 'zeroing pump', Colors.orange),
    (MachineSubstate.errorNoAC, 'no AC power', Colors.red),
    (MachineSubstate.errorFrontSwitchOff, 'front switch off', Colors.red),
    (MachineSubstate.errorPumpZero, 'error', Colors.red),
    (MachineSubstate.errorPumpNeedsCalibration, 'error', Colors.red),
    (MachineSubstate.errorPumpFault, 'error', Colors.red),
    (MachineSubstate.errorPumpSilent, 'error', Colors.red),
  ]) {
    testWidgets('idle/${substate.name} is not shown as ready and clears', (
      tester,
    ) async {
      final bengle = _TestBengle();
      await pumpStatusBar(tester, bengle);
      expectChip(tester, 'Bengle · idle', Colors.green);

      bengle.emitStateAndSubstate(MachineState.idle, substate);
      await tester.pump();
      await tester.pump();
      expectChip(tester, 'Bengle · $label', color);
      expect(find.text('Bengle · idle'), findsNothing);

      bengle.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      await tester.pump();
      await tester.pump();
      expectChip(tester, 'Bengle · idle', Colors.green);
    });
  }

  testWidgets('follows the front switch sequence of a real Bengle', (
    tester,
  ) async {
    final bengle = _TestBengle();
    await pumpStatusBar(tester, bengle);

    for (final (state, substate, label, color) in [
      (
        MachineState.idle,
        MachineSubstate.errorFrontSwitchOff,
        'front switch off',
        Colors.red,
      ),
      (
        MachineState.busy,
        MachineSubstate.pumpZeroing,
        'zeroing pump',
        Colors.orange,
      ),
      (MachineState.idle, MachineSubstate.idle, 'idle', Colors.green),
    ]) {
      bengle.emitStateAndSubstate(state, substate);
      await tester.pump();
      await tester.pump();
      expectChip(tester, 'Bengle · $label', color);
    }
  });

  testWidgets('errorNoAC on a DE1 keeps the idle indication', (tester) async {
    final de1 = TestDe1(name: 'DE1');
    await pumpStatusBar(tester, de1);

    de1.emitStateAndSubstate(MachineState.idle, MachineSubstate.errorNoAC);
    await tester.pump();
    await tester.pump();

    expectChip(tester, 'DE1 · idle', Colors.green);
  });

  testWidgets('a fault substate does not hide sleep', (tester) async {
    final bengle = _TestBengle();
    await pumpStatusBar(tester, bengle);

    bengle.emitStateAndSubstate(
      MachineState.sleeping,
      MachineSubstate.errorFrontSwitchOff,
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Bengle · sleep'), findsOneWidget);
  });
}
