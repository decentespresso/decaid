import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/onboarding_feature/steps/login_step.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/app_log_upload_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/mock_settings_service.dart';

const _loginPath = '/support/api/login_test';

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

/// Answers `/login_test` with a token, holding the response until the matching
/// gate is completed so a test controls which response lands first.
class _GatedBackend {
  final Map<String, Completer<void>> _gates = {};
  final List<String> passwords = [];
  int loginRequests = 0;

  Completer<void> gateFor(String password) =>
      _gates.putIfAbsent(password, Completer<void>.new);

  MockClient get client => MockClient((request) async {
    final authorization = request.headers['authorization'] ?? '';
    final decoded = utf8.decode(
      base64Decode(authorization.replaceFirst('Basic ', '')),
    );
    final password = decoded.substring(decoded.indexOf(':') + 1);
    if (request.url.path == _loginPath) {
      loginRequests++;
      passwords.add(password);
      final gate = _gates[password];
      if (gate != null) await gate.future;
      return http.Response('token-$password', 200);
    }
    return http.Response('', 404);
  });
}

class _FailingSeenWrites extends MockSettingsService {
  bool failNext = false;
  int seenWrites = 0;

  @override
  Future<void> setAccountStepSeen(bool value) async {
    seenWrites++;
    if (failNext) {
      failNext = false;
      throw StateError('simulated account step write failure');
    }
    await super.setAccountStepSeen(value);
  }
}

class _Harness {
  _Harness({
    required this.controller,
    required this.settings,
    required this.credentials,
    required this.backend,
  });

  final OnboardingController controller;
  final SettingsController settings;
  final _CredentialStore credentials;
  final _GatedBackend backend;
}

Future<_Harness> _pump(
  WidgetTester tester, {
  MockSettingsService? service,
  bool Function()? holdWelcome,
  Completer<void>? releaseWelcome,
}) async {
  final settingsService = service ?? MockSettingsService();
  await settingsService.setOnboardingCompleted(false);
  await settingsService.setAccountStepSeen(false);
  final settings = SettingsController(settingsService);
  await settings.loadSettings();
  final credentials = _CredentialStore();
  final backend = _GatedBackend();
  final controller = OnboardingController(
    steps: [
      OnboardingStep(
        id: 'welcome',
        shouldShow: () async {
          if (holdWelcome?.call() ?? false) await releaseWelcome!.future;
          return true;
        },
        builder: (_) => const Text('welcome step'),
      ),
      createLoginStep(
        accountService: DecentAccountService(
          httpClient: backend.client,
          credentialStore: credentials,
        ),
        settingsController: settings,
      ),
      OnboardingStep(
        id: 'sentinel',
        shouldShow: () async => true,
        builder: (_) => const Text('sentinel step'),
      ),
    ],
  );
  addTearDown(controller.dispose);
  await controller.initialize();
  await tester.pumpWidget(
    ShadApp(home: OnboardingView(controller: controller)),
  );
  await tester.pump();
  controller.advance();
  await controller.whenIdle;
  await tester.pumpAndSettle();
  return _Harness(
    controller: controller,
    settings: settings,
    credentials: credentials,
    backend: backend,
  );
}

Future<void> _submit(WidgetTester tester, String email, String password) async {
  final fields = find.byType(ShadInput);
  await tester.enterText(fields.at(0), email);
  await tester.enterText(fields.at(1), password);
  await tester.tap(find.text('Login'));
  await tester.pump();
}

void main() {
  testWidgets('a pending sign-in holds the visit and commits its own '
      'credentials', (tester) async {
    final harness = await _pump(tester);
    expect(harness.controller.currentStepId, 'login');

    harness.backend.gateFor('first-pass');
    await _submit(tester, 'first@example.com', 'first-pass');

    expect(harness.backend.loginRequests, 1);
    expect(
      harness.controller.isActionPending,
      isTrue,
      reason: 'the request already writes credentials, so it owns the visit',
    );
    expect(harness.controller.canGoBack, isFalse);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(
      harness.controller.currentStepId,
      'login',
      reason: 'system back cannot supersede a sign-in that is writing',
    );

    harness.backend.gateFor('first-pass').complete();
    await tester.pumpAndSettle();

    expect(harness.controller.currentStepId, 'sentinel');
    expect(harness.credentials.values['email'], 'first@example.com');
    expect(harness.credentials.values['password'], 'token-first-pass');
    expect(harness.settings.accountStepSeen, isTrue);
    expect(harness.backend.loginRequests, 1);
  });

  testWidgets('a login tap after the step moved on sends no request', (
    tester,
  ) async {
    final harness = await _pump(tester);
    final loginButton = find.text('Login');
    expect(loginButton, findsOneWidget);

    final staleTap = tester.widget<ShadButton>(
      find.ancestor(of: loginButton, matching: find.byType(ShadButton)),
    );
    final submit = staleTap.onPressed!;

    harness.controller.advance();
    await harness.controller.whenIdle;
    expect(harness.controller.currentStepId, 'sentinel');

    submit();
    await tester.pumpAndSettle();

    expect(
      harness.backend.loginRequests,
      0,
      reason: 'a stale tap must not start an authentication write',
    );
    expect(harness.credentials.values, isEmpty);
    expect(harness.settings.accountStepSeen, isFalse);
    expect(harness.controller.currentStepId, 'sentinel');
  });

  testWidgets('a failed account-seen write surfaces a retry instead of '
      'acknowledging the decision', (tester) async {
    final service = _FailingSeenWrites();
    final harness = await _pump(tester, service: service);
    service.seenWrites = 0;
    service.failNext = true;

    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();

    expect(service.seenWrites, 1);
    expect(
      harness.controller.currentStepId,
      'login',
      reason: 'the decision was not stored, so the step is not left',
    );
    expect(await service.accountStepSeen(), isFalse);
    expect(harness.settings.accountStepSeen, isFalse);
    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);

    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await tester.pumpAndSettle();

    expect(service.seenWrites, 2);
    expect(await service.accountStepSeen(), isTrue);
    expect(harness.controller.currentStepId, 'sentinel');
    expect(find.byKey(OnboardingView.retryButtonKey), findsNothing);
  });

  testWidgets('a login tap during an in-flight back navigation sends no '
      'request and commits no decision', (tester) async {
    var holdWelcome = false;
    final release = Completer<void>();
    final harness = await _pump(
      tester,
      holdWelcome: () => holdWelcome,
      releaseWelcome: release,
    );
    expect(harness.controller.currentStepId, 'login');

    holdWelcome = true;
    final back = harness.controller.back();
    await tester.pump();

    await _submit(tester, 'race@example.com', 'race-pass');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      harness.backend.loginRequests,
      0,
      reason: 'a tap that arrives during navigation owns no visit',
    );
    expect(harness.credentials.values, isEmpty);
    expect(
      harness.settings.accountStepSeen,
      isFalse,
      reason: 'the refused tap commits no account decision',
    );
    expect(harness.controller.isActionPending, isFalse);

    holdWelcome = false;
    release.complete();
    expect(await back, OnboardingTransition.accepted);
    await tester.pumpAndSettle();

    expect(harness.controller.currentStepId, 'welcome');
    expect(harness.settings.accountStepSeen, isFalse);
    expect(harness.backend.loginRequests, 0);
  });

  testWidgets('a sign-in that lands after its controller is disposed commits '
      'no decision while the form is still mounted', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settingsService = MockSettingsService();
    await settingsService.setOnboardingCompleted(false);
    await settingsService.setAccountStepSeen(false);
    final settings = SettingsController(settingsService);
    await settings.loadSettings();
    final credentials = _CredentialStore();
    final backend = _GatedBackend();
    final accountService = DecentAccountService(
      httpClient: backend.client,
      credentialStore: credentials,
    );
    final uploadService = AppLogUploadService(
      accountService: accountService,
      consentStore: AccountConsentStore(credentialStore: credentials),
      preferences: await SharedPreferences.getInstance(),
      logFilePath: 'unused-log.txt',
      machineIdentity: () => null,
      initialDelay: const Duration(days: 1),
    );
    addTearDown(uploadService.dispose);
    final controller = OnboardingController(
      steps: [
        createLoginStep(
          accountService: accountService,
          settingsController: settings,
          appLogUploadService: uploadService,
        ),
      ],
    );
    await controller.initialize();
    await tester.pumpWidget(
      ShadApp(home: OnboardingView(controller: controller)),
    );
    await tester.pumpAndSettle();
    expect(controller.currentStepId, 'login');

    final shareLogs = find.byKey(const Key('onboarding-app-log-upload'));
    await tester.ensureVisible(shareLogs);
    await tester.tap(shareLogs);
    await tester.pump();

    backend.gateFor('late-pass');
    await _submit(tester, 'late@example.com', 'late-pass');
    expect(backend.loginRequests, 1);
    expect(
      find.byType(ShadInput),
      findsNWidgets(2),
      reason: 'the form is still mounted and only the visit can refuse it',
    );

    controller.dispose();

    backend.gateFor('late-pass').complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      credentials.values['password'],
      'token-late-pass',
      reason: 'the credential service accepts the sign-in it authenticated',
    );
    expect(
      settings.accountStepSeen,
      isFalse,
      reason: 'the disposed controller owns no account-step decision',
    );
    expect(
      uploadService.enabled,
      isFalse,
      reason: 'the disposed controller owns no app log consent',
    );
    expect(
      controller.isActionPending,
      isFalse,
      reason: 'the released sign-in still hands the visit back',
    );
    expect(controller.currentStepId, 'login');
    expect(find.byType(ShadInput), findsNWidgets(2));
  });

  testWidgets('a sign-in that lands after its view is gone commits nothing', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final settingsService = MockSettingsService();
    await settingsService.setOnboardingCompleted(false);
    await settingsService.setAccountStepSeen(false);
    final settings = SettingsController(settingsService);
    await settings.loadSettings();
    final credentials = _CredentialStore();
    final backend = _GatedBackend();
    final accountService = DecentAccountService(
      httpClient: backend.client,
      credentialStore: credentials,
    );
    final uploadService = AppLogUploadService(
      accountService: accountService,
      consentStore: AccountConsentStore(credentialStore: credentials),
      preferences: await SharedPreferences.getInstance(),
      logFilePath: 'unused-log.txt',
      machineIdentity: () => null,
      initialDelay: const Duration(days: 1),
    );
    addTearDown(uploadService.dispose);
    final controller = OnboardingController(
      steps: [
        createLoginStep(
          accountService: accountService,
          settingsController: settings,
          appLogUploadService: uploadService,
        ),
      ],
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(
      ShadApp(home: OnboardingView(controller: controller)),
    );
    await tester.pumpAndSettle();
    expect(controller.currentStepId, 'login');

    final shareLogs = find.byKey(const Key('onboarding-app-log-upload'));
    await tester.ensureVisible(shareLogs);
    await tester.tap(shareLogs);
    await tester.pump();

    backend.gateFor('late-pass');
    await _submit(tester, 'late@example.com', 'late-pass');
    expect(backend.loginRequests, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    backend.gateFor('late-pass').complete();
    await tester.pumpAndSettle();

    expect(
      credentials.values['password'],
      'token-late-pass',
      reason: 'the credential service accepts the sign-in it authenticated',
    );
    expect(
      settings.accountStepSeen,
      isFalse,
      reason: 'a disposed login form must not commit the step decision',
    );
    expect(
      controller.isActionPending,
      isFalse,
      reason: 'the released sign-in still hands the visit back',
    );
    expect(
      uploadService.enabled,
      isFalse,
      reason: 'a disposed login form must not enable app log sharing',
    );
    expect(controller.currentStepId, 'login');
  });
}
