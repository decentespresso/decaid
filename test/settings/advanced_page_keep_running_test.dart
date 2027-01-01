import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/settings/advanced_page.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_settings_service.dart';

void main() {
  const label = 'Keep Decaid running in the background';

  Future<(SettingsController, MockSettingsService)> pumpPage(
    WidgetTester tester, {
    List<bool>? batteryPrompts,
    MockSettingsService? service,
    bool requireAttemptedFlag = true,
  }) async {
    final settingsService = service ?? MockSettingsService();
    final controller = SettingsController(settingsService);
    addTearDown(controller.dispose);
    await controller.loadSettings();
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: AdvancedPage(
            controller: controller,
            requestBatteryOptimizationExemption: () async {
              batteryPrompts?.add(true);
              final attempted = await settingsService
                  .keepServiceRunningBatteryExemptionRequested();
              if (requireAttemptedFlag && !attempted) {
                throw StateError(
                  'the attempted prompt must be persisted before asking',
                );
              }
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (controller, settingsService);
  }

  testWidgets(
    'toggle persists both ways and prompts for the battery exemption only '
    'when enabling',
    (tester) async {
      final prompts = <bool>[];
      final (controller, service) = await pumpPage(
        tester,
        batteryPrompts: prompts,
      );

      final toggle = find.widgetWithText(ShadSwitch, label);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<ShadSwitch>(toggle).value, isFalse);
      expect(
        find.textContaining(
          'Keeps the API, plugins and integrations available while the '
          'machine is off',
        ),
        findsOneWidget,
      );

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.keepServiceRunning, isTrue);
      expect(await service.keepServiceRunning(), isTrue);
      expect(tester.widget<ShadSwitch>(toggle).value, isTrue);
      expect(prompts, hasLength(1));

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.keepServiceRunning, isFalse);
      expect(await service.keepServiceRunning(), isFalse);
      expect(prompts, hasLength(1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'a denied battery exemption is not prompted again after re-enabling or '
    'app recreation',
    (tester) async {
      final prompts = <bool>[];
      final (controller, service) = await pumpPage(
        tester,
        batteryPrompts: prompts,
      );

      final toggle = find.widgetWithText(ShadSwitch, label);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.keepServiceRunning, isTrue);
      expect(prompts, hasLength(1));
      expect(
        await service.keepServiceRunningBatteryExemptionRequested(),
        isTrue,
      );

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.keepServiceRunning, isFalse);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.keepServiceRunning, isTrue);
      expect(
        prompts,
        hasLength(1),
        reason: 'disabling and re-enabling must not prompt again',
      );

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.keepServiceRunning, isFalse);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final (recreatedController, _) = await pumpPage(
        tester,
        batteryPrompts: prompts,
        service: service,
      );
      expect(
        recreatedController.keepServiceRunningBatteryExemptionRequested,
        isTrue,
      );
      final recreatedToggle = find.widgetWithText(ShadSwitch, label);
      await tester.ensureVisible(recreatedToggle);
      await tester.pumpAndSettle();

      await tester.tap(recreatedToggle);
      await tester.pumpAndSettle();
      expect(recreatedController.keepServiceRunning, isTrue);
      expect(
        prompts,
        hasLength(1),
        reason: 'the attempted prompt must survive app recreation',
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'overlapping enables share one battery exemption prompt while the '
    'attempt write is pending',
    (tester) async {
      final prompts = <bool>[];
      final service = _DelayedExemptionSettingsService();
      await pumpPage(tester, batteryPrompts: prompts, service: service);
      final toggle = find.widgetWithText(ShadSwitch, label);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      final onChanged = tester.widget<ShadSwitch>(toggle).onChanged!;

      onChanged(true);
      onChanged(true);
      await tester.pump();

      expect(service.exemptionWrites, 1);
      expect(prompts, isEmpty);
      expect(
        await service.keepServiceRunningBatteryExemptionRequested(),
        isFalse,
      );

      service.writeRelease.complete();
      await tester.pumpAndSettle();

      expect(prompts, hasLength(1));
      expect(service.exemptionWrites, 1);
      expect(
        await service.keepServiceRunningBatteryExemptionRequested(),
        isTrue,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'persistence failures show feedback and wait for retry before prompting',
    (tester) async {
      final prompts = <bool>[];
      final service = _FailOnceExemptionSettingsService();
      final (controller, _) = await pumpPage(
        tester,
        batteryPrompts: prompts,
        service: service,
        requireAttemptedFlag: false,
      );
      final toggle = find.widgetWithText(ShadSwitch, label);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.keepServiceRunning, isTrue);
      expect(prompts, isEmpty);
      expect(find.textContaining('Failed to save settings'), findsOneWidget);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(prompts, hasLength(1));

      final failing = _FailSetKeepServiceRunningSettingsService();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final (controller2, _) = await pumpPage(
        tester,
        batteryPrompts: prompts,
        service: failing,
        requireAttemptedFlag: false,
      );
      final toggle2 = find.widgetWithText(ShadSwitch, label);
      await tester.ensureVisible(toggle2);
      await tester.pumpAndSettle();
      await tester.tap(toggle2);
      await tester.pumpAndSettle();
      expect(controller2.keepServiceRunning, isFalse);
      expect(prompts, hasLength(1));
      expect(find.textContaining('Failed to save settings'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('toggle is hidden off Android', (tester) async {
    await pumpPage(tester);
    expect(find.text(label), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

class _DelayedExemptionSettingsService extends MockSettingsService {
  final writeRelease = Completer<void>();
  int exemptionWrites = 0;

  @override
  Future<void> setKeepServiceRunningBatteryExemptionRequested(
    bool value,
  ) async {
    exemptionWrites++;
    if (exemptionWrites == 1) {
      await writeRelease.future;
    }
    await super.setKeepServiceRunningBatteryExemptionRequested(value);
  }
}

class _FailOnceExemptionSettingsService extends MockSettingsService {
  var failed = false;

  @override
  Future<void> setKeepServiceRunningBatteryExemptionRequested(
    bool value,
  ) async {
    if (!failed) {
      failed = true;
      throw StateError('simulated exemption persistence failure');
    }
    await super.setKeepServiceRunningBatteryExemptionRequested(value);
  }
}

class _FailSetKeepServiceRunningSettingsService extends MockSettingsService {
  @override
  Future<void> setKeepServiceRunning(bool value) async {
    throw StateError('simulated keep-running persistence failure');
  }
}
