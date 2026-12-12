import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:reaprime/src/account/account_page.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/services/app_log_upload_service.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Store implements CredentialStore {
  final Map<String, String> values = <String, String>{};
  bool failWrites = false;

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    if (failWrites) throw StateError('storage unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

class _Browser implements OAuthBrowserAdapter, OAuthWebsiteSignOutLauncher {
  bool signOutResult = true;
  final List<Uri> signOutUris = <Uri>[];

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async => null;

  @override
  Future<void> close() async {}

  @override
  Future<bool> openSignOutPage(Uri uri) async {
    signOutUris.add(uri);
    return signOutResult;
  }
}

final Uri _redirect = Uri.parse('http://127.0.0.1:8721/callback');

String _sessionEnvelope(String state) => jsonEncode(<String, Object?>{
  'v': 1,
  'state': state,
  'accountId': 'acct-1',
  'accessToken': 'at-1',
  'refreshToken': 'rt-1',
  'expiresAt': clock
      .now()
      .add(const Duration(hours: 1))
      .toUtc()
      .toIso8601String(),
});

({DecentAccountService service, _Browser browser}) buildLinkedService() {
  final store = _Store();
  store.values[kDecentOAuthSessionStoreKey] = _sessionEnvelope('active');
  final browser = _Browser();
  final client = DecentOAuthClient(
    httpClient: http_testing.MockClient((request) async {
      if (request.url.path == '/support/api/account') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'account_id': 'acct-1',
            'email': 'user@example.com',
          }),
          200,
        );
      }
      return http.Response('', 204);
    }),
    browserAdapter: browser,
    redirectUri: _redirect,
  );
  final provider = DecentOAuthSessionProvider(
    client: client,
    credentialStore: store,
  );
  final service = DecentAccountService(
    httpClient: http_testing.MockClient(
      (request) async => http.Response('', 204),
    ),
    credentialStore: store,
    baseUrl: 'https://decentespresso.com',
    oauthClient: client,
    oauthSessionProvider: provider,
  );
  return (service: service, browser: browser);
}

class _FakeService extends DecentAccountService {
  _FakeService()
    : super(
        httpClient: http_testing.MockClient(
          (request) async => http.Response('', 204),
        ),
        credentialStore: _Store(),
      );

  bool signedIn = true;
  String? retainedEmail;
  Object? logoutFailure;
  Completer<void>? logoutGate;
  int logoutCalls = 0;
  int websiteSignOutCalls = 0;
  int signInCalls = 0;
  Completer<DecentWebsiteSignOut>? websiteGate;
  DecentWebsiteSignOut websiteSignOut = DecentWebsiteSignOut.opened;

  @override
  bool get oauthEnabled => true;

  @override
  Future<DecentSignInOutcome> signInWithDecent({
    bool switchAccount = false,
  }) async {
    signInCalls++;
    signedIn = true;
    retainedEmail = null;
    return DecentSignInOutcome.signedIn;
  }

  @override
  Future<bool> isLoggedIn() async => signedIn;

  @override
  Future<bool> hasLinkedAccount() async => signedIn;

  @override
  Future<bool> legacyAccountMigratable() async => false;

  @override
  Future<String?> retainedAccountEmail() async => retainedEmail;

  @override
  Future<String?> getEmail() async => 'user@example.com';

  @override
  Future<void> logout() async {
    logoutCalls++;
    final gate = logoutGate;
    if (gate != null) await gate.future;
    final failure = logoutFailure;
    if (failure != null) {
      signedIn = false;
      throw failure;
    }
    signedIn = false;
  }

  @override
  Future<DecentWebsiteSignOut> openWebsiteSignOut() async {
    websiteSignOutCalls++;
    return websiteGate?.future ?? websiteSignOut;
  }
}

Future<AppLogUploadService> buildUpload(
  DecentAccountService service, {
  required bool failWrites,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = _Store()..failWrites = failWrites;
  final upload = AppLogUploadService(
    accountService: service,
    consentStore: AccountConsentStore(credentialStore: store),
    preferences: await SharedPreferences.getInstance(),
    logFilePath: 'unused',
    machineIdentity: () => null,
    initialDelay: const Duration(days: 1),
  );
  return upload;
}

Widget _page(DecentAccountService service, {AppLogUploadService? upload}) =>
    ShadApp(
      home: AccountPage(accountService: service, appLogUploadService: upload),
    );

void main() {
  testWidgets('unlink leaves website logout as a separate explicit action', (
    tester,
  ) async {
    final world = buildLinkedService();
    await world.service.initialize();

    await tester.pumpWidget(_page(world.service));
    await tester.pumpAndSettle();
    expect(find.text('Logged In'), findsOneWidget);

    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pumpAndSettle();

    expect(find.text('Link Your Account'), findsOneWidget);
    expect(find.byKey(const Key('account-unlink-notice')), findsOneWidget);
    expect(world.browser.signOutUris, isEmpty);
    expect(
      find.textContaining('website session has not been changed'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('account-website-sign-out')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Decaid cannot confirm the website sign-out'),
      findsOneWidget,
    );
    expect(
      world.browser.signOutUris.single.toString(),
      'https://decentespresso.com/support/logout',
    );
    expect(find.byKey(const Key('account-unlink-retry')), findsNothing);
    expect(find.byKey(const Key('account-website-sign-out')), findsOneWidget);
  });

  testWidgets('unlink keeps the account unlinked when no browser opens', (
    tester,
  ) async {
    final world = buildLinkedService();
    world.browser.signOutResult = false;
    await world.service.initialize();

    await tester.pumpWidget(_page(world.service));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pumpAndSettle();

    expect(find.text('Link Your Account'), findsOneWidget);
    expect(find.textContaining('Account unlinked from Decaid'), findsOneWidget);
    expect(await world.service.hasLinkedAccount(), isFalse);
    expect(world.browser.signOutUris, isEmpty);

    await tester.tap(find.byKey(const Key('account-website-sign-out')));
    await tester.pumpAndSettle();
    expect(find.textContaining('no browser opened'), findsOneWidget);
    expect(await world.service.hasLinkedAccount(), isFalse);

    world.browser.signOutResult = true;
    await tester.tap(find.byKey(const Key('account-website-sign-out')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Decaid cannot confirm the website sign-out'),
      findsOneWidget,
    );
    expect(world.browser.signOutUris, hasLength(2));
  });

  testWidgets('a failed unlink offers a retry that unlinks', (tester) async {
    final service = _FakeService()..logoutFailure = StateError('not durable');

    await tester.pumpWidget(_page(service));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Account unlinked'), findsNothing);
    expect(
      find.textContaining('could not confirm this account was removed'),
      findsOneWidget,
    );

    expect(service.websiteSignOutCalls, 0);
    expect(find.byKey(const Key('account-website-sign-out')), findsNothing);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pumpAndSettle();
    expect(service.signInCalls, 0);

    service.logoutFailure = null;
    await tester.tap(find.byKey(const Key('account-unlink-retry')));
    await tester.pumpAndSettle();

    expect(service.logoutCalls, 2);
    expect(find.byKey(const Key('account-unlink-retry')), findsNothing);
    expect(find.textContaining('Account unlinked from Decaid'), findsOneWidget);
  });

  testWidgets('a second tap cannot start a concurrent unlink', (tester) async {
    final service = _FakeService()..logoutGate = Completer<void>();

    await tester.pumpWidget(_page(service));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pump();

    expect(service.logoutCalls, 1);

    service.logoutGate!.complete();
    await tester.pumpAndSettle();

    expect(service.logoutCalls, 1);
    expect(service.websiteSignOutCalls, 0);
  });

  testWidgets('leaving during unlink never launches website logout', (
    tester,
  ) async {
    final service = _FakeService()..logoutGate = Completer<void>();
    await tester.pumpWidget(_page(service));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pump();
    await tester.pumpWidget(const ShadApp(home: SizedBox()));
    service.logoutGate!.complete();
    await tester.pumpAndSettle();
    expect(service.websiteSignOutCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an optional website launch blocks duplicate launch and concurrent sign-in',
    (tester) async {
      final service = _FakeService()
        ..websiteGate = Completer<DecentWebsiteSignOut>();
      await tester.pumpWidget(_page(service));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('account-unlink')));
      await tester.pumpAndSettle();
      final websiteButton = find.byKey(const Key('account-website-sign-out'));
      await tester.tap(websiteButton);
      await tester.pumpAndSettle();
      await tester.tap(websiteButton);
      await tester.tap(find.text('Sign in with Decent'));
      await tester.pumpAndSettle();
      expect(service.websiteSignOutCalls, 1);
      expect(service.signInCalls, 0);
      service.websiteGate!.complete(DecentWebsiteSignOut.opened);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign in with Decent'));
      await tester.pumpAndSettle();
      expect(service.signInCalls, 1);
      expect(find.byKey(const Key('account-unlink-notice')), findsNothing);
    },
  );

  testWidgets('a failed log upload disable still unlinks', (tester) async {
    final service = _FakeService();
    final upload = await buildUpload(service, failWrites: true);
    addTearDown(upload.dispose);

    await tester.pumpWidget(_page(service, upload: upload));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pumpAndSettle();

    expect(service.logoutCalls, 1);
    expect(find.textContaining('Account unlinked from Decaid'), findsOneWidget);
  });

  testWidgets('a retained account keeps an unlink action', (tester) async {
    final service = _FakeService()
      ..signedIn = false
      ..retainedEmail = 'user@example.com';

    await tester.pumpWidget(_page(service));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('account-retained')), findsOneWidget);
    expect(find.text('user@example.com'), findsOneWidget);

    await tester.tap(find.byKey(const Key('account-retained-unlink')));
    await tester.pumpAndSettle();

    expect(service.logoutCalls, 1);
    expect(service.websiteSignOutCalls, 0);
  });

  testWidgets('a successful relink clears the optional website logout action', (
    tester,
  ) async {
    final service = _FakeService();
    await tester.pumpWidget(_page(service));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account-unlink')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('account-website-sign-out')), findsOneWidget);

    await tester.tap(find.text('Sign in with Decent'));
    await tester.pumpAndSettle();

    expect(find.text('Logged In'), findsOneWidget);
    expect(find.byKey(const Key('account-unlink-notice')), findsNothing);
    expect(find.byKey(const Key('account-website-sign-out')), findsNothing);
    expect(service.websiteSignOutCalls, 0);
  });
}
