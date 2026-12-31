import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/util/shot_chart.dart';

void main() {
  final shotStartTime = DateTime(2026, 1, 1, 12);
  final sampleTimestamp = shotStartTime.add(const Duration(seconds: 1));

  ShotSnapshot snapshot({bool withScale = true}) {
    return ShotSnapshot(
      machine: MachineSnapshot(
        timestamp: sampleTimestamp,
        state: const MachineStateSnapshot(
          state: MachineState.espresso,
          substate: MachineSubstate.pouring,
        ),
        flow: 2.4,
        pressure: 9.1,
        targetFlow: 2.0,
        targetPressure: 8.5,
        mixTemperature: 92.0,
        groupTemperature: 88.0,
        targetMixTemperature: 93.0,
        targetGroupTemperature: 89.0,
        profileFrame: 10,
        steamTemperature: 140,
      ),
      scale: withScale
          ? WeightSnapshot(
              timestamp: sampleTimestamp,
              weight: 36.5,
              weightFlow: 1.8,
            )
          : null,
    );
  }

  Future<LineChartData> pumpChart(
    WidgetTester tester, {
    required bool isLiveShot,
    bool withScale = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ShotChart(
            shotSnapshots: [snapshot(withScale: withScale)],
            shotStartTime: shotStartTime,
            isLiveShot: isLiveShot,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.widget<LineChart>(find.byType(LineChart)).data;
  }

  List<String> tooltipTexts(LineChartData data, List<int> barIndexes) {
    final getTooltipItems = data.lineTouchData.touchTooltipData.getTooltipItems;
    final spots = [
      for (final index in barIndexes)
        LineBarSpot(
          data.lineBarsData[index],
          index,
          data.lineBarsData[index].spots.first,
        ),
    ];
    return getTooltipItems(spots).map((item) => item!.text).toList();
  }

  for (final isLiveShot in [false, true]) {
    final chartKind = isLiveShot ? 'live' : 'history';

    testWidgets('$chartKind shot chart weight tooltip shows measured grams', (
      tester,
    ) async {
      final data = await pumpChart(tester, isLiveShot: isLiveShot);

      expect(data.lineBarsData, hasLength(11));
      expect(data.lineBarsData[9].spots.single.y, closeTo(3.65, 1e-9));
      expect(data.lineBarsData[10].spots.single.y, closeTo(1.8, 1e-9));
      expect(tooltipTexts(data, [9, 10]), [
        'Weight: 36.5 g',
        'Weight flow: 1.8 g/s',
      ]);
    });

    testWidgets(
      '$chartKind shot chart keeps flow, pressure and temperature tooltips',
      (tester) async {
        final data = await pumpChart(tester, isLiveShot: isLiveShot);

        expect(data.lineBarsData[0].spots.single.y, closeTo(2.4, 1e-9));
        expect(data.lineBarsData[1].spots.single.y, closeTo(9.1, 1e-9));
        expect(tooltipTexts(data, [0, 1, 4]), [
          'Flow: 2.4 ml/s',
          'Pressure: 9.1 bar',
          'Group temp: 88.0 °C',
        ]);
      },
    );
  }

  testWidgets('shot chart without scale keeps pressure and flow tooltips', (
    tester,
  ) async {
    final data = await pumpChart(tester, isLiveShot: false, withScale: false);

    expect(data.lineBarsData, hasLength(9));
    expect(tooltipTexts(data, [0, 1]), ['Flow: 2.4 ml/s', 'Pressure: 9.1 bar']);
  });
}
