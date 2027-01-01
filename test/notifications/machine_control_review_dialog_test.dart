import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/notifications/machine_control_review_dialog.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

void main() {
  Future<bool?> review(WidgetTester tester, String choice) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showMachineControlReview(
              context,
              pluginName: 'Skale',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Allow Skale to control the machine?'), findsOneWidget);
    await tester.tap(find.text(choice));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('Allow grants', (tester) async {
    expect(await review(tester, 'Allow'), isTrue);
  });

  testWidgets('Not now declines', (tester) async {
    expect(await review(tester, 'Not now'), isFalse);
  });

  test('review names the manifest being authorized', () {
    final notice = NativeNotification(
      namespace: NotificationNamespace.plugin,
      sourceId: 'review.plugin',
      sourceName: 'Old plugin name',
      id: 'host.machine-control',
      message: 'Refused',
    );
    final reviewed = PluginManifest.fromJson({
      'id': 'review.plugin',
      'name': 'New plugin name',
      'author': 'Test',
      'description': 'Test',
      'version': '1.1.0',
      'apiVersion': 1,
      'settings': <String, dynamic>{},
      'api': <Object>[],
    });
    expect(
      machineControlReviewPluginName(
        notice: notice,
        reviewedManifest: reviewed,
      ),
      'New plugin name',
    );
    expect(
      machineControlReviewPluginName(notice: notice, reviewedManifest: null),
      'Old plugin name',
    );
  });
}
