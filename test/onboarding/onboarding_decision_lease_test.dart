import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/onboarding_feature/steps/login_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/shot_upload_step.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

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

class _GatedSettingsService extends MockSettingsService {
  Completer<void>? decisionGate;
  int decisionWrites = 0;
  Completer<void>? accountSeenGate;
  int accountSeenWrites = 0;

  @override
  Future<void> setShotUploadDecision(bool value) async {
    decisionWrites++;
    final gate = decisionGate;
    if (gate != null) await gate.future;
    await super.setShotUploadDecision(value);
  }

  @override
  Future<void> setAccountStepSeen(bool value) async {
    accountSeenWrites++;
    final gate = accountSeenGate;
    if (gate != null) await gate.future;
    await super.setAccountStepSeen(value);
  }
}

OnboardingStep _text(String id, String label) => OnboardingStep(
  id: id,
  shouldShow: () async => true,
  builder: (_) => Center(child: Text(label)),
);

Future<OnboardingController> _pump(
  WidgetTester tester,
  OnboardingStep step,
) async {
  final controller = OnboardingController(
    steps: [_text('welcome', 'welcome step'), step, _text('sentinel', 'done')],
  );
  addTearDown(controller.dispose);
  await controller.initialize();
  await tester.pumpWidget(
    ShadApp(home: OnboardingView(controller: controller)),
  );
  await tester.pumpAndSettle();
  controller.advance();
  await controller.whenIdle;
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  testWidgets('a pending consent write blocks back navigation', (tester) async {
    final service = _GatedSettingsService();
    await service.setOnboardingCompleted(false);
    await service.setShotUploadStepSeen(false);
    final credentials = _CredentialStore();
    await credentials.write(key: 'email', value: 'user@example.com');
    await credentials.write(key: 'password', value: 'cryptpw');
    final settings = SettingsController(service);
    await settings.loadSettings();
    final account = DecentAccountService(
      httpClient: MockClient((_) async => http.Response('cryptpw', 200)),
      credentialStore: credentials,
    );

    final controller = await _pump(
      tester,
      createShotUploadStep(
        accountService: account,
        settingsController: settings,
        persistedAutoUpload: () async => null,
      ),
    );

    expect(find.text(shotUploadCopy), findsOneWidget);
    expect(find.byKey(OnboardingView.backButtonKey), findsOneWidget);

    service.decisionGate = Completer<void>();
    await tester.tap(find.text('Not now'));
    await tester.pump();

    expect(service.decisionWrites, 1);
    expect(find.byKey(OnboardingView.backButtonKey), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(
      controller.currentStepId,
      'shot-upload',
      reason: 'back navigation is refused while the decision is committing',
    );
    expect(controller.isActionPending, isTrue);

    service.decisionGate!.complete();
    await tester.pumpAndSettle();

    expect(controller.currentStepId, 'sentinel');
    expect(settings.shotUploadPendingDecision, isFalse);
    expect(service.decisionWrites, 1);
    expect(controller.isActionPending, isFalse);
  });

  testWidgets('a pending account write blocks back navigation', (tester) async {
    final service = _GatedSettingsService();
    await service.setOnboardingCompleted(false);
    await service.setAccountStepSeen(false);
    service.accountSeenWrites = 0;
    final settings = SettingsController(service);
    await settings.loadSettings();
    final account = DecentAccountService(
      httpClient: MockClient(
        (_) async => throw http.ClientException('offline'),
      ),
      credentialStore: _CredentialStore(),
    );

    final controller = await _pump(
      tester,
      createLoginStep(accountService: account, settingsController: settings),
    );

    expect(find.text('Continue offline'), findsOneWidget);

    service.accountSeenGate = Completer<void>();
    await tester.tap(find.text('Continue offline'));
    await tester.pump();

    expect(service.accountSeenWrites, 1);

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(
      controller.currentStepId,
      'login',
      reason: 'back navigation is refused while the decision is committing',
    );
    expect(controller.isActionPending, isTrue);

    service.accountSeenGate!.complete();
    await tester.pumpAndSettle();

    expect(controller.currentStepId, 'sentinel');
    expect(settings.accountStepSeen, isTrue);
    expect(service.accountSeenWrites, 1);
  });
}
