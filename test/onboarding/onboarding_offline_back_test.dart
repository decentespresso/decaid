import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/onboarding_feature/steps/login_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/shot_upload_step.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/mock_settings_service.dart';

class _CredentialStore implements CredentialStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete({required String key}) async => values.remove(key);

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }
}

class _OfflineFlow {
  _OfflineFlow({required this.controller, required this.settings});

  final OnboardingController controller;
  final SettingsController settings;
}

Future<_OfflineFlow> _pumpOfflineFlow(
  WidgetTester tester, {
  bool linked = false,
}) async {
  final service = MockSettingsService();
  await service.setOnboardingCompleted(false);
  await service.setAccountStepSeen(false);
  await service.setShotUploadStepSeen(false);
  final settings = SettingsController(service);
  await settings.loadSettings();
  final credentials = _CredentialStore();
  if (linked) {
    await credentials.write(key: 'email', value: 'linked@example.com');
    await credentials.write(key: 'password', value: 'stored-token');
  }
  final accountService = DecentAccountService(
    httpClient: MockClient((_) async => throw Exception('offline')),
    credentialStore: credentials,
  );
  final controller = OnboardingController(
    steps: [
      OnboardingStep(
        id: 'welcome',
        shouldShow: () async => !settings.onboardingCompleted,
        builder: (_) => const Text('welcome step'),
      ),
      createLoginStep(
        accountService: accountService,
        settingsController: settings,
      ),
      createShotUploadStep(
        accountService: accountService,
        settingsController: settings,
      ),
      OnboardingStep(
        id: 'later',
        shouldShow: () async => true,
        builder: (_) => const Text('later step'),
      ),
    ],
  );
  addTearDown(controller.dispose);
  await controller.initialize();
  await tester.pumpWidget(
    ShadApp(home: OnboardingView(controller: controller)),
  );
  await tester.pumpAndSettle();
  return _OfflineFlow(controller: controller, settings: settings);
}

void main() {
  setUp(() {
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('an unlinked offline account skips the upload choice and back '
      'reaches the first-run screens', (tester) async {
    final flow = await _pumpOfflineFlow(tester);
    expect(flow.controller.currentStepId, 'welcome');

    flow.controller.advance();
    await flow.controller.whenIdle;
    await tester.pumpAndSettle();
    expect(flow.controller.currentStepId, 'login');

    await tester.tap(find.text('Continue offline'));
    await tester.pumpAndSettle();

    expect(
      flow.controller.activeStepIds,
      isNot(contains('shot-upload')),
      reason: 'an unlinked installation has no account to upload shots to',
    );
    expect(flow.controller.currentStepId, 'later');
    expect(flow.settings.accountStepSeen, isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(
      flow.controller.currentStepId,
      'login',
      reason:
          'back returns the account step shown in this run, not the '
          'ineligible upload stage',
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(
      flow.controller.currentStepId,
      'welcome',
      reason: 'the next back reaches the first-run screen',
    );
    expect(find.text('welcome step'), findsOneWidget);
    expect(
      flow.settings.shotUploadStepSeen,
      isFalse,
      reason: 'skipping the stage records no upload decision',
    );
  });

  testWidgets('a linked account keeps the upload choice in the flow', (
    tester,
  ) async {
    final flow = await _pumpOfflineFlow(tester, linked: true);
    expect(flow.controller.currentStepId, 'welcome');
    expect(flow.controller.activeStepIds, contains('shot-upload'));

    flow.controller.advance();
    await flow.controller.whenIdle;
    await tester.pumpAndSettle();

    expect(flow.controller.currentStepId, 'shot-upload');
    expect(find.text(shotUploadCopy), findsOneWidget);
  });
}
