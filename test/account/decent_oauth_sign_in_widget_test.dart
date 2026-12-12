import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:logging/logging.dart';
import 'package:reaprime/src/account/account_page.dart';
import 'package:reaprime/src/account/decent_login_form.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/theme/theme.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class _FakeCredentialStore implements CredentialStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read({required String key}) async => _values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    _values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    _values.remove(key);
  }
}

class _FakeAccountService extends DecentAccountService {
  _FakeAccountService({required this.enabled})
    : super(
        httpClient: http_testing.MockClient(
          (_) async => http.Response('unexpected request', 500),
        ),
        credentialStore: _FakeCredentialStore(),
      );

  final bool enabled;

  DecentSignInOutcome outcome = DecentSignInOutcome.signedIn;
  DecentLegacySignInAvailability legacyAvailability =
      DecentLegacySignInAvailability.available;
  Object? failure;
  Completer<void>? gate;
  bool signedIn = false;
  bool migratable = false;
  int signInCalls = 0;
  int cancelCalls = 0;
  int loginCalls = 0;

  @override
  bool get oauthEnabled => enabled;

  @override
  Future<DecentSignInOutcome> signInWithDecent({bool switchAccount = false}) {
    signInCalls++;
    return _signIn();
  }

  Future<DecentSignInOutcome> _signIn() async {
    final pending = gate;
    if (pending != null) await pending.future;
    final error = failure;
    if (error != null) throw error;
    signedIn =
        outcome == DecentSignInOutcome.signedIn ||
        outcome == DecentSignInOutcome.migratedLegacyAccount ||
        outcome == DecentSignInOutcome.signedInWithPendingLegacyCleanup;
    return outcome;
  }

  @override
  Future<DecentLegacySignInAvailability> legacySignInAvailability() async =>
      legacyAvailability;

  @override
  void cancelDecentSignIn() {
    cancelCalls++;
  }

  @override
  Future<bool> legacyAccountMigratable() async => migratable;

  @override
  Future<bool> login(String email, String password) async {
    loginCalls++;
    final pending = gate;
    if (pending != null) await pending.future;
    return true;
  }

  @override
  Future<bool> isLoggedIn() async => signedIn;

  @override
  Future<bool> hasLinkedAccount() async => signedIn;

  @override
  Future<String?> getEmail() async => 'user@example.com';

  @override
  Future<void> logout() async {
    signedIn = false;
  }
}

Widget _app(Widget child, {ThemeMode themeMode = ThemeMode.system}) => ShadApp(
  theme: buildDecentTheme(),
  darkTheme: buildDecentTheme(brightness: Brightness.dark),
  themeMode: themeMode,
  home: Scaffold(body: child),
);

Future<void> _pumpForm(
  WidgetTester tester,
  _FakeAccountService service, {
  VoidCallback? onSecondary,
  VoidCallback? onSuccess,
  VoidCallback? onLoginEnd,
  bool Function()? onLoginStart,
  ThemeMode themeMode = ThemeMode.system,
}) {
  return tester.pumpWidget(
    _app(
      DecentLoginForm(
        accountService: service,
        onSuccess: onSuccess ?? () {},
        secondaryLabel: onSecondary == null ? null : 'Cancel',
        onSecondary: onSecondary,
        onLoginStart: onLoginStart,
        onLoginEnd: onLoginEnd,
      ),
      themeMode: themeMode,
    ),
  );
}

void main() {
  testWidgets('legacy mode keeps the email and password form', (tester) async {
    final service = _FakeAccountService(enabled: false);
    await _pumpForm(tester, service);
    await tester.pump();

    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.text('Login'), findsOneWidget);
    expect(find.text('Sign in with Decent'), findsNothing);

    await tester.enterText(find.byType(ShadInput).first, 'user@example.com');
    await tester.enterText(find.byType(ShadInput).last, 'secret');
    await tester.tap(find.text('Login'));
    await tester.pump();

    expect(service.loginCalls, 1);
  });

  testWidgets('OAuth mode offers only the browser button', (tester) async {
    final service = _FakeAccountService(enabled: true);
    await _pumpForm(tester, service);

    expect(find.text('Sign in with Decent'), findsOneWidget);
    expect(find.text('Email'), findsNothing);
    expect(find.text('Password'), findsNothing);
    expect(find.text('Login'), findsNothing);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();

    expect(service.signInCalls, 1);
    expect(service.loginCalls, 0);
  });

  for (final oauth in [true, false]) {
    for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        '${oauth ? 'OAuth' : 'Legacy'} progress contrasts with the primary button in ${themeMode.name} mode',
        (tester) async {
          final service = _FakeAccountService(enabled: oauth)
            ..gate = Completer<void>();
          await _pumpForm(tester, service, themeMode: themeMode);
          await tester.pump();

          await tester.tap(find.text(oauth ? 'Sign in with Decent' : 'Login'));
          await tester.pump();

          final indicator = find.byType(CircularProgressIndicator);
          final theme = ShadTheme.of(tester.element(indicator));
          expect(
            theme.brightness,
            themeMode == ThemeMode.dark ? Brightness.dark : Brightness.light,
          );
          final colors = theme.colorScheme;
          expect(
            tester.widget<CircularProgressIndicator>(indicator).color,
            colors.primaryForeground,
          );
          expect(colors.primaryForeground, isNot(colors.primary));

          service.gate!.complete();
          await tester.pumpWidget(_app(const SizedBox()));
        },
      );
    }
  }

  testWidgets('a retired legacy account is never offered a password form', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: false)
      ..legacyAvailability = DecentLegacySignInAvailability.retired;
    await _pumpForm(tester, service, onSecondary: () {});
    await tester.pump();

    expect(find.byType(ShadInput), findsNothing);
    expect(find.text('Login'), findsNothing);
    expect(
      find.text('Password sign-in is no longer available for this account.'),
      findsOneWidget,
    );
    expect(find.text('Cancel'), findsOneWidget);
  });

  testWidgets('an unreadable credential state is reported without a form', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: false)
      ..legacyAvailability = DecentLegacySignInAvailability.unverified;
    await _pumpForm(tester, service);
    await tester.pump();

    expect(find.byType(ShadInput), findsNothing);
    expect(
      find.text(
        'Sign-in is temporarily unavailable. Restart Decaid and try again.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a pending legacy cleanup still reports a completed sign-in', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: true)
      ..outcome = DecentSignInOutcome.signedInWithPendingLegacyCleanup;
    var successes = 0;
    await _pumpForm(tester, service, onSuccess: () => successes++);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();

    expect(successes, 1);
    expect(find.textContaining('could not be removed yet'), findsOneWidget);
  });

  testWidgets('user cancellation clears progress without linking', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: true)
      ..gate = Completer<void>();
    var successes = 0;
    var loginEnd = 0;
    await _pumpForm(
      tester,
      service,
      onSecondary: () => fail('secondary must cancel, not navigate'),
      onSuccess: () => successes++,
      onLoginEnd: () => loginEnd++,
    );

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pump();

    expect(service.cancelCalls, 1);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(successes, 0);
    expect(loginEnd, 1);
    expect(await service.isLoggedIn(), isFalse);

    service.gate!.complete();
    await tester.pump();
    expect(successes, 0);
    expect(find.text('Sign in with Decent'), findsOneWidget);
  });

  testWidgets('disposing the form cancels its outstanding attempt', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: true)
      ..gate = Completer<void>();
    await _pumpForm(tester, service);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();
    expect(service.cancelCalls, 0);

    await tester.pumpWidget(_app(const SizedBox()));
    expect(service.cancelCalls, 1);
    service.gate!.complete();
  });

  for (final kind in DecentOAuthSessionErrorKind.values) {
    testWidgets('session ${kind.name} reports a safe diagnostic', (
      tester,
    ) async {
      const sensitiveDetail = 'access_token=secret-token&code=secret-code';
      final service = _FakeAccountService(enabled: true)
        ..failure = DecentOAuthSessionException(kind, sensitiveDetail);
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      var successes = 0;
      await _pumpForm(tester, service, onSuccess: () => successes++);

      await tester.tap(find.text('Sign in with Decent'));
      await tester.pump();

      final expectedMessage = switch (kind) {
        DecentOAuthSessionErrorKind.storageFailure => 'Decaid could not securely save your sign-in. Check the app installation.',
        DecentOAuthSessionErrorKind.superseded =>
          'Sign-in was cancelled. Try again.',
        _ => 'Sign-in could not be completed. Try again.',
      };
      expect(find.text(expectedMessage), findsOneWidget);
      expect(find.textContaining(sensitiveDetail), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(successes, 0);
      final diagnostics = records.where(
        (record) => record.loggerName == 'DecentLoginForm',
      );
      expect(diagnostics, hasLength(1));
      expect(
        diagnostics.single.message,
        'Decent sign-in failed (session.${kind.name})',
      );
      expect(diagnostics.single.error, isNull);
      expect(diagnostics.single.stackTrace, isNull);
      expect(
        records.map((record) => record.toString()).join(),
        isNot(contains(sensitiveDetail)),
      );
    });
  }

  testWidgets('missing browser is recoverable and retry succeeds', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: true)
      ..failure = const DecentOAuthException(
        DecentOAuthErrorKind.browserUnavailable,
        'no browser',
      );
    var successes = 0;
    await _pumpForm(tester, service, onSuccess: () => successes++);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();

    expect(
      find.text(
        'No web browser is available. Install or open a browser, then try again.',
      ),
      findsOneWidget,
    );
    expect(successes, 0);

    service.failure = null;
    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();

    expect(service.signInCalls, 2);
    expect(successes, 1);
    expect(find.textContaining('No web browser is available'), findsNothing);
  });

  testWidgets('an occupied callback port reports actionable guidance', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: true)
      ..failure = const DecentOAuthException(
        DecentOAuthErrorKind.portUnavailable,
        'address in use',
      );
    await _pumpForm(tester, service);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();

    expect(
      find.text('Port 8721 is used by another app. Close it, then try again.'),
      findsOneWidget,
    );
  });

  testWidgets('a different account is refused without changing state', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: true)
      ..outcome = DecentSignInOutcome.differentAccount;
    var successes = 0;
    await _pumpForm(tester, service, onSuccess: () => successes++);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pump();

    expect(
      find.text(
        'Another Decent account is linked. Unlink it before signing in again.',
      ),
      findsOneWidget,
    );
    expect(successes, 0);
  });

  testWidgets('AccountPage offers migration only for linked legacy users', (
    tester,
  ) async {
    final service = _FakeAccountService(enabled: true)..signedIn = true;
    await tester.pumpWidget(_app(AccountPage(accountService: service)));
    await tester.pumpAndSettle();

    expect(find.text('Logged In'), findsOneWidget);
    expect(find.byKey(const Key('account-migration-card')), findsNothing);
    expect(find.text('Unlink Account'), findsOneWidget);

    service.migratable = true;
    await tester.pumpWidget(_app(AccountPage(accountService: service)));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('account-migration-card')), findsOneWidget);
    expect(find.text('Sign in with Decent'), findsOneWidget);
    expect(find.text('Email'), findsNothing);
    expect(find.text('Unlink Account'), findsOneWidget);
  });

  testWidgets('a linked account can be unlinked from the page', (tester) async {
    final service = _FakeAccountService(enabled: true)..signedIn = true;
    await tester.pumpWidget(_app(AccountPage(accountService: service)));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Unlink Account'));
    await tester.pumpAndSettle();

    expect(service.signedIn, isFalse);
    expect(find.text('Link Your Account'), findsOneWidget);
  });
}
