import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/settings/advanced_page.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_settings_service.dart';

class _Manager extends Fake implements PluginManager {
  @override
  bool dispatchMetricsEnabled = false;
}

void main() {
  testWidgets('Advanced toggles plugin timing for this session', (
    tester,
  ) async {
    final manager = _Manager();
    final controller = SettingsController(MockSettingsService());
    addTearDown(controller.dispose);
    await controller.loadSettings();
    await tester.pumpWidget(
      ShadApp(
        home: AdvancedPage(controller: controller, pluginManager: manager),
      ),
    );
    await tester.pumpAndSettle();
    final toggle = find.ancestor(
      of: find.text('Plugin dispatch timing'),
      matching: find.byType(ShadSwitch),
    );
    expect(manager.dispatchMetricsEnabled, false);
    for (final enabled in [true, false]) {
      await tester.tapAt(
        tester.getTopLeft(toggle) +
            Offset(12, tester.getSize(toggle).height / 2),
      );
      await tester.pumpAndSettle();
      expect(manager.dispatchMetricsEnabled, enabled);
    }
  });
}
