import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/home_feature/forms/steam_form.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  Future<SteamFormSettings?> pumpAndApply(
    WidgetTester tester,
    SteamFormSettings settings,
  ) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SteamFormSettings? applied;
    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: SteamForm(
            steamSettings: settings,
            apply: (value) => applied = value,
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Apply'));
    await tester.pump();
    return applied;
  }

  ShadSlider sliderAt(WidgetTester tester, int index) =>
      tester.widgetList<ShadSlider>(find.byType(ShadSlider)).elementAt(index);

  for (final (duration, flow) in [(255, 2.5), (1, 0.4), (42, 2.0)]) {
    testWidgets('accepts imported $duration s and $flow ml/s unchanged', (
      tester,
    ) async {
      final applied = await pumpAndApply(
        tester,
        SteamFormSettings(
          steamEnabled: true,
          targetTemp: 160,
          targetDuration: duration,
          targetFlow: flow,
        ),
      );

      final durationSlider = sliderAt(tester, 1);
      expect(durationSlider.initialValue, duration.toDouble());
      expect(durationSlider.min, lessThanOrEqualTo(duration));
      expect(durationSlider.max, greaterThanOrEqualTo(duration));

      final flowSlider = sliderAt(tester, 2);
      expect(flowSlider.initialValue, flow);
      expect(flowSlider.min, lessThanOrEqualTo(flow));
      expect(flowSlider.max, greaterThanOrEqualTo(flow));

      expect(find.text('Steam duration: $duration seconds'), findsOneWidget);
      expect(applied?.targetDuration, duration);
      expect(applied?.targetFlow, flow);
    });
  }
}
