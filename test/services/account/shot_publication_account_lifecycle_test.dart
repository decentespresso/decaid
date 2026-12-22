import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/main.dart'
    show
        bindShotPublicationGrantLifecycle,
        ShotPublicationGrantLifecycleBinding;
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/skin_feature/skin_publication_bridge.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import '../../helpers/mock_settings_service.dart';

const _base = 'https://decentespresso.com';
const _accountId = 'acct-1';
const _activeSkinId = 'alpha';
const _inactiveSkinId = 'beta';
const _controlSkinId = 'gamma';
const _activeSkinKey = 'skin:alpha';
const _inactiveSkinKey = 'skin:beta';
const _activeInstallationId = 'active-install-old';
const _inactiveInstallationId = 'inactive-install-old';
const _controlInstallationId = 'control-install-old';
const _port = 3001;
const _validUrl = 'https://decentespresso.com/shot/DE1-123/1700000123';
const _installationMarkerName = '.rea_installation_id';
final _redirect = Uri.parse('com.decentespresso.decaid:/oauth2redirect');

class _BackingStore implements CredentialStore {
  final Map<String, String> values = <String, String>{};
  final Set<String> permanentlyFailingDeletes = <String>{};
  final Set<String> permanentlyFailingWrites = <String>{};
  final Set<String> silentlyDroppedWrites = <String>{};
  final Map<String, int> deleteFailuresRemaining = <String, int>{};
  final List<String> operations = <String>[];

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    if (permanentlyFailingWrites.contains(key)) {
      operations.add('write-failed:$key');
      throw StateError('write failed: $key');
    }
    if (silentlyDroppedWrites.contains(key)) {
      operations.add('write-dropped:$key');
      return;
    }
    values[key] = value;
    operations.add('write:$key');
  }

  @override
  Future<void> delete({required String key}) async {
    if (permanentlyFailingDeletes.contains(key)) {
      operations.add('delete-failed:$key');
      throw StateError('delete failed: $key');
    }
    final remaining = deleteFailuresRemaining[key] ?? 0;
    if (remaining > 0) {
      deleteFailuresRemaining[key] = remaining - 1;
      operations.add('delete-failed:$key');
      throw StateError('delete failed: $key');
    }
    values.remove(key);
    operations.add('delete:$key');
  }
}

class _Backend {
  final List<http.Request> requests = <http.Request>[];
  final List<http.Request> shareRequests = <http.Request>[];
  int tokenCalls = 0;
  int bearerIdentityStatus = 200;
  String accountId = _accountId;

  http.Client client() => MockClient(_handle);

  Future<http.Response> _handle(http.Request request) async {
    requests.add(request);
    final url = request.url.toString();
    if (url == '$_base/support/oauth2/token') {
      tokenCalls++;
      return http.Response(
        jsonEncode(<String, Object?>{
          'access_token': 'at-$tokenCalls',
          'refresh_token': 'rt-$tokenCalls',
          'expires_in': 3600,
        }),
        200,
      );
    }
    if (url == '$_base/support/api/account') {
      if ((request.headers['authorization'] ?? '').startsWith('Bearer ')) {
        if (bearerIdentityStatus != 200) {
          return http.Response('', bearerIdentityStatus);
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'account_id': accountId,
            'email': 'owner@example.com',
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode(<String, Object?>{'account_id': accountId}),
        200,
      );
    }
    if (request.url.path == '/support/api/shot_share') {
      shareRequests.add(request);
      return http.Response('{"url":"$_validUrl"}', 200);
    }
    if (request.url.path == '/support/api/sn') {
      return http.Response('1337 DE-DE1220V-00001', 200);
    }
    if (request.url.path == '/support/api/logout') {
      return http.Response('', 204);
    }
    if (request.url.path == '/support/api/login_test') {
      return http.Response('legacy-token', 200);
    }
    return http.Response('{}', 200);
  }
}

class _Browser implements OAuthBrowserAdapter, OAuthWebsiteSignOutLauncher {
  int launches = 0;
  Uri? lastAuthorizationUri;

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async {
    launches++;
    lastAuthorizationUri = authorizationUri;
    final state =
        validator.expectedState ?? authorizationUri.queryParameters['state'];
    if (state == null) return null;
    return _redirect.replace(
      queryParameters: <String, String>{
        'code': 'code-$launches',
        'state': state,
      },
    );
  }

  @override
  Future<void> close() async {}

  @override
  Future<bool> openSignOutPage(Uri uri) async => true;
}

class _Process {
  _Process({
    required this.account,
    required this.oauthSession,
    required this.grants,
    required this.consent,
    required this.publication,
    required this.storage,
    required this.binding,
  });

  final DecentAccountService account;
  final DecentOAuthSessionProvider oauthSession;
  final ShotPublicationGrantStore grants;
  final AccountConsentStore consent;
  final ShotPublicationService publication;
  final WebUIStorage storage;
  final ShotPublicationGrantLifecycleBinding binding;
  late final SkinPublicationBridge bridge;
  ShotPublicationHostSession? session;
}

class _Lifecycle {
  _Lifecycle() {
    tmpRoot = Directory.systemTemp.createTempSync('shot_publication_lifecycle');
    webUIDir = Directory('${tmpRoot.path}/web-ui')..createSync(recursive: true);
  }

  final _BackingStore legacy = _BackingStore();
  final _BackingStore oauth = _BackingStore();
  final _Backend backend = _Backend();
  final _Browser browser = _Browser();
  final List<ShotPublicationPromptDetails> prompts =
      <ShotPublicationPromptDetails>[];
  ShotPublicationChoice? promptChoice = ShotPublicationChoice.deny;
  DateTime now = DateTime(2026, 1, 1);
  bool live = true;
  late final Directory tmpRoot;
  late final Directory webUIDir;
  final List<SettingsController> _settingsControllers = <SettingsController>[];
  final List<ShotPublicationGrantLifecycleBinding> _bindings =
      <ShotPublicationGrantLifecycleBinding>[];

  Future<void> dispose() async {
    for (final binding in _bindings) {
      await binding.dispose();
    }
    for (final controller in _settingsControllers) {
      controller.dispose();
    }
    if (tmpRoot.existsSync()) tmpRoot.deleteSync(recursive: true);
  }

  Future<ShotPublicationChoice?> _prompt(ShotPublicationPromptDetails details) {
    prompts.add(details);
    return Future<ShotPublicationChoice?>.value(promptChoice);
  }

  String markerPath(String skinId) =>
      '${webUIDir.path}/$skinId/$_installationMarkerName';

  String? marker(String skinId) {
    final file = File(markerPath(skinId));
    if (!file.existsSync()) return null;
    return file.readAsStringSync().trim();
  }

  String? installationIdFor(_Process process, String skinId) => process.storage
      .publicationInstallationIdForPath('${webUIDir.path}/$skinId');

  Future<void> ensureManagedSkins() async {
    final metadataFile = File('${webUIDir.path}/.rea_metadata.json');
    if (metadataFile.existsSync()) return;
    final metadata = <String, Object?>{};
    for (final entry in <String, String>{
      _activeSkinId: _activeInstallationId,
      _inactiveSkinId: _inactiveInstallationId,
      _controlSkinId: _controlInstallationId,
    }.entries) {
      final dir = Directory('${webUIDir.path}/${entry.key}')
        ..createSync(recursive: true);
      File('${dir.path}/skin-manifest.json').writeAsStringSync(
        jsonEncode({'id': entry.key, 'name': entry.key, 'version': '1.0.0'}),
      );
      File('${dir.path}/index.html')
          .writeAsStringSync('<html>${entry.value}</html>');
      File('${dir.path}/$_installationMarkerName')
          .writeAsStringSync(entry.value);
      metadata[entry.key] = <String, Object?>{
        'skinId': entry.key,
        'sourceUrl': 'github_branch:acme/${entry.key}@main',
        'installedAt': '2026-01-01T00:00:00.000',
      };
    }
    metadataFile.writeAsStringSync(jsonEncode(metadata));
  }

  Future<_Process> start() async {
    await ensureManagedSkins();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    _settingsControllers.add(settings);
    final storage = WebUIStorage(settings, webUIDir: webUIDir);
    final oauthClient = DecentOAuthClient(
      httpClient: backend.client(),
      browserAdapter: browser,
      redirectUri: _redirect,
    );
    final oauthSession = DecentOAuthSessionProvider(
      client: oauthClient,
      credentialStore: oauth,
      quarantine: legacy,
    );
    await oauthSession.load();
    final account = DecentAccountService(
      httpClient: backend.client(),
      credentialStore: legacy,
      baseUrl: _base,
      oauthClient: oauthClient,
      oauthSessionProvider: oauthSession,
    );
    final consent = AccountConsentStore(credentialStore: legacy);
    final grants = ShotPublicationGrantStore(credentialStore: legacy);
    final proxy = DecentProxyService(
      httpClient: backend.client(),
      accountService: account,
      requireConsent: (_) async => fail('read consent must not be asked'),
      baseUrl: _base,
    );
    ShotPublicationHostView activeView() => ShotPublicationHostView(
      skinKey: _activeSkinKey,
      skinLabel: _activeSkinId,
      installationId: storage.publicationInstallationIdForPath(
        '${webUIDir.path}/$_activeSkinId',
      ),
      port: _port,
      servingGeneration: 1,
    );
    final authorizer = ShotPublicationAuthorizer(
      grants: grants,
      prompt: _prompt,
      currentAccountId: account.currentAccountId,
      accountGeneration: () => account.authenticationGeneration,
      resolveToken: (_) => null,
      activeHostView: activeView,
      now: () => now,
    );
    final publication = ShotPublicationService(
      authorizer: authorizer,
      proxy: proxy,
      beforeHostAuthorization: storage.ensurePublicationInstallationIdentities,
    );
    final binding = bindShotPublicationGrantLifecycle(
      grants,
      account.accountBindingChanges,
      webUIStorage: storage,
    );
    _bindings.add(binding);
    await storage.initialize(downloadRemote: false);
    await account.initialize();
    await account.accountReady;
    await binding.settle();
    final process = _Process(
      account: account,
      oauthSession: oauthSession,
      grants: grants,
      consent: consent,
      publication: publication,
      storage: storage,
      binding: binding,
    );
    process.bridge = SkinPublicationBridge(
      port: _port,
      currentSession: () => process.session,
      publish: (hostSession, {required serial, required shotId}) =>
          publication.publishFromHost(
            session: hostSession,
            serial: serial,
            shotId: shotId,
          ),
    );
    return process;
  }

  Future<void> openDocument(_Process process) async {
    final bound = await process.publication.bindHostDocument(port: _port);
    expect(bound, isNotNull);
    process.session = ShotPublicationHostSession(
      port: _port,
      isLive: () => live,
      boundView: bound,
    );
    await process.binding.settle();
  }

  Future<Map<String, dynamic>> publish(_Process process, {int id = 1}) async {
    if (process.session == null) await openDocument(process);
    final replies = <String>[];
    await process.bridge.handleNativeMessage(
      data: jsonEncode(<String, Object?>{
        'id': id,
        'serial': 'DE1-123',
        'shotId': '1700000000',
      }),
      sourceOrigin: WebUri('http://localhost:$_port'),
      isMainFrame: true,
      reply: replies.add,
    );
    await process.binding.settle();
    expect(replies, hasLength(1));
    return jsonDecode(replies.single) as Map<String, dynamic>;
  }

  Future<void> signIn(_Process process) async {
    final outcome = await process.account.signInWithDecent();
    expect(outcome, DecentSignInOutcome.signedIn);
    await process.account.accountReady;
    await process.binding.settle();
  }

  Future<void> signOut(_Process process) async {
    await process.account.logout();
    await process.binding.settle();
  }

  Future<void> allowPersistently(_Process process) async {
    final promptsBefore = prompts.length;
    final sharesBefore = backend.shareRequests.length;
    promptChoice = ShotPublicationChoice.alwaysAllow;
    final reply = await publish(process);
    expect(reply['status'], 200);
    expect(reply['body'], <String, Object?>{'shared': true, 'url': _validUrl});
    expect(prompts, hasLength(promptsBefore + 1));
    expect(backend.shareRequests, hasLength(sharesBefore + 1));
  }
}

Future<void> _runLifecycle(
  _Lifecycle lifecycle,
  Future<void> Function() body, {
  required String unhandledReason,
}) async {
  final uncaught = <Object>[];
  Object? failure;
  StackTrace? failureStack;
  try {
    await runZonedGuarded(() async {
      try {
        await body();
      } catch (error, stackTrace) {
        failure = error;
        failureStack = stackTrace;
      }
    }, (error, stackTrace) => uncaught.add(error));
  } finally {
    await lifecycle.dispose();
  }
  if (failure != null) {
    Error.throwWithStackTrace(failure!, failureStack!);
  }
  expect(uncaught, isEmpty, reason: unhandledReason);
}

Future<void> _expectConsentUnchanged(
  _Lifecycle lifecycle,
  String? before,
) async {
  expect(before, isNotNull);
  expect(lifecycle.legacy.values['account_proxy_consent'], before);
  expect(
    await AccountConsentStore(credentialStore: lifecycle.legacy)
        .read(_activeSkinKey),
    AccountConsentDecision.allowed,
  );
}

void _expectStaleGrantRecord(_Lifecycle lifecycle) {
  final raw = lifecycle.legacy.values[ShotPublicationGrantStore.storageKey];
  expect(raw, isNotNull);
  final decoded = jsonDecode(raw!) as List<dynamic>;
  final installationIds = <String>{
    for (final item in decoded)
      (item as Map<String, dynamic>)['install'] as String,
  };
  expect(installationIds, contains(_activeInstallationId));
  expect(installationIds, contains(_inactiveInstallationId));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('control: explicit Always allow publishes without prompting across '
      'ordinary restarts', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];

        await lifecycle.allowPersistently(first);
        expect(
          await first.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isTrue,
        );

        lifecycle.promptChoice = ShotPublicationChoice.deny;
        final second = await lifecycle.publish(first);
        expect(second['status'], 200);
        expect(lifecycle.prompts, hasLength(1));
        expect(lifecycle.backend.shareRequests, hasLength(2));
        expect(lifecycle.marker(_activeSkinId), _activeInstallationId);
        expect(lifecycle.marker(_inactiveSkinId), _inactiveInstallationId);
        expect(lifecycle.marker(_controlSkinId), _controlInstallationId);

        final restarted = await lifecycle.start();
        final third = await lifecycle.publish(restarted);
        expect(third['status'], 200);
        expect(third['body'], <String, Object?>{
          'shared': true,
          'url': _validUrl,
        });
        expect(lifecycle.prompts, hasLength(1));
        expect(lifecycle.backend.shareRequests, hasLength(3));
        expect(lifecycle.marker(_activeSkinId), _activeInstallationId);
        expect(lifecycle.marker(_inactiveSkinId), _inactiveInstallationId);
        expect(lifecycle.marker(_controlSkinId), _controlInstallationId);
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: publication control leaked an error',
    );
  });

  test('unlink with failing grant deletion, restart and same-account sign-in '
      'never silently authorizes publication', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
        await lifecycle.allowPersistently(first);
        expect(
          await first.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isTrue,
        );

        lifecycle.legacy.permanentlyFailingDeletes.add(
          ShotPublicationGrantStore.storageKey,
        );
        await lifecycle.signOut(first);

        expect(
          lifecycle.marker(_activeSkinId),
          _activeInstallationId,
          reason:
              'LIFECYCLE_RED: a confirmed durable clear must preserve the '
              'ordinary installation identities',
        );
        expect(lifecycle.marker(_controlSkinId), _controlInstallationId);

        final unlinked = await lifecycle.start();
        expect(await unlinked.account.hasLinkedAccount(), isFalse);
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        final whileUnlinked = await lifecycle.publish(unlinked);
        expect(whileUnlinked['status'], 412);
        expect((whileUnlinked['body'] as Map)['code'], 'account_not_linked');
        expect(lifecycle.prompts, hasLength(1));
        expect(lifecycle.backend.shareRequests, hasLength(1));

        await lifecycle.signIn(unlinked);

        final returned = await lifecycle.start();
        expect(await returned.account.currentAccountId(), _accountId);
        final afterReturn = await lifecycle.publish(returned);
        expect(
          afterReturn['status'],
          403,
          reason:
              'LIFECYCLE_RED: an invalidated grant from an unlinked account '
              'must prompt instead of publishing silently',
        );
        expect((afterReturn['body'] as Map)['code'], 'denied');
        expect(
          lifecycle.prompts,
          hasLength(2),
          reason: 'LIFECYCLE_RED: the bridge must prompt after invalidation',
        );
        expect(
          lifecycle.backend.shareRequests,
          hasLength(1),
          reason: 'LIFECYCLE_RED: denial after invalidation must not dispatch',
        );
        expect(
          await returned.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isFalse,
        );
        expect(lifecycle.marker(_activeSkinId), _activeInstallationId);
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: failed grant deletion during unlink leaked '
          'an unhandled error',
    );
  });

  test('transient grant deletion failure before restart is recovered by normal '
      'sign-in cleanup', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
        await lifecycle.allowPersistently(first);

        lifecycle.legacy.deleteFailuresRemaining[ShotPublicationGrantStore
                .storageKey] =
            1;
        await lifecycle.signOut(first);

        final unlinked = await lifecycle.start();
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        expect((await lifecycle.publish(unlinked))['status'], 412);
        expect(lifecycle.prompts, hasLength(1));
        expect(lifecycle.backend.shareRequests, hasLength(1));

        await lifecycle.signIn(unlinked);

        final returned = await lifecycle.start();
        final afterReturn = await lifecycle.publish(returned);
        expect(afterReturn['status'], 403);
        expect((afterReturn['body'] as Map)['code'], 'denied');
        expect(lifecycle.prompts, hasLength(2));
        expect(lifecycle.backend.shareRequests, hasLength(1));
        expect(
          await returned.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isFalse,
        );
        expect(lifecycle.marker(_activeSkinId), _activeInstallationId);
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: transient deletion failure leaked an '
          'unhandled error',
    );
  });

  test('failed grant deletion and overwrite during account transitions do '
      'not leak an unhandled async error', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
        await lifecycle.allowPersistently(first);

        lifecycle.legacy.permanentlyFailingDeletes.add(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.legacy.permanentlyFailingWrites.add(
          ShotPublicationGrantStore.storageKey,
        );
        await lifecycle.signOut(first);
        expect(
          await first.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isFalse,
        );
        expect(lifecycle.marker(_activeSkinId), isNull);
        expect(lifecycle.marker(_controlSkinId), _controlInstallationId);

        final unlinked = await lifecycle.start();
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        expect((await lifecycle.publish(unlinked))['status'], 412);
        await lifecycle.signIn(unlinked);
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: failed grant deletion and overwrite leaked an '
          'unhandled async error',
    );
  });

  test('failed grant overwrite read-back during account transitions does not '
      'leak an unhandled async error', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
        await lifecycle.allowPersistently(first);

        lifecycle.legacy.permanentlyFailingDeletes.add(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.legacy.silentlyDroppedWrites.add(
          ShotPublicationGrantStore.storageKey,
        );
        await lifecycle.signOut(first);
        expect(
          await first.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isFalse,
        );
        expect(
          lifecycle.legacy.values[ShotPublicationGrantStore.storageKey],
          contains(_accountId),
        );
        expect(lifecycle.marker(_activeSkinId), isNull);

        final unlinked = await lifecycle.start();
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        expect((await lifecycle.publish(unlinked))['status'], 412);
        await lifecycle.signIn(unlinked);
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: failed grant overwrite read-back leaked an '
          'unhandled async error',
    );
  });

  test('replacement control: an invalidated grant of the previous account is '
      'not used by the replacing account', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
        await lifecycle.allowPersistently(first);

        lifecycle.legacy.permanentlyFailingDeletes.add(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.legacy.permanentlyFailingWrites.add(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.backend.accountId = 'acct-2';
        final outcome = await first.account.signInWithDecent(
          switchAccount: true,
        );
        expect(outcome, DecentSignInOutcome.signedIn);
        await first.account.accountReady;
        await first.binding.settle();

        final replaced = await lifecycle.start();
        expect(await replaced.account.currentAccountId(), 'acct-2');
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        final afterReplace = await lifecycle.publish(replaced);
        expect(afterReplace['status'], 403);
        expect((afterReplace['body'] as Map)['code'], 'denied');
        expect(lifecycle.prompts, hasLength(2));
        expect(lifecycle.backend.shareRequests, hasLength(1));
        expect(
          await replaced.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            'acct-2',
          ),
          isFalse,
        );
        expect(lifecycle.marker(_activeSkinId), isNotNull);
        expect(lifecycle.marker(_activeSkinId), isNot(_activeInstallationId));
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: replacement with failed grant clearing leaked '
          'an unhandled async error',
    );
  });

  test('failed grant deletion and overwrite revoke every granted managed '
      'installation on unlink, restart and same-account sign-in', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
        await lifecycle.allowPersistently(first);
        await first.grants.grant(
          skinKey: _inactiveSkinKey,
          skinLabel: _inactiveSkinId,
          accountId: _accountId,
          installationId: _inactiveInstallationId,
        );
        expect(
          await first.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isTrue,
        );
        expect(
          await first.grants.has(
            _inactiveSkinKey,
            _inactiveInstallationId,
            _accountId,
          ),
          isTrue,
        );

        lifecycle.legacy.permanentlyFailingDeletes.add(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.legacy.permanentlyFailingWrites.add(
          ShotPublicationGrantStore.storageKey,
        );
        await lifecycle.signOut(first);

        expect(
          await first.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isFalse,
          reason: 'failed clear must disable the grants in this process',
        );
        _expectStaleGrantRecord(lifecycle);
        expect(
          lifecycle.marker(_activeSkinId),
          isNull,
          reason:
              'LIFECYCLE_RED: an unconfirmed durable grant clear must revoke '
              'the installed publication identity of the active granted skin',
        );
        expect(
          lifecycle.marker(_inactiveSkinId),
          isNull,
          reason:
              'LIFECYCLE_RED: an unconfirmed durable grant clear must revoke '
              'the installed publication identity of every granted skin',
        );
        expect(
          lifecycle.marker(_controlSkinId),
          _controlInstallationId,
          reason: 'an installation without a grant must keep its identity',
        );

        final unlinked = await lifecycle.start();
        expect(await unlinked.account.hasLinkedAccount(), isFalse);
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        final whileUnlinked = await lifecycle.publish(unlinked);
        expect(whileUnlinked['status'], 412);
        expect((whileUnlinked['body'] as Map)['code'], 'account_not_linked');
        expect(lifecycle.prompts, hasLength(1));
        expect(lifecycle.backend.shareRequests, hasLength(1));
        _expectStaleGrantRecord(lifecycle);
        expect(lifecycle.marker(_activeSkinId), isNotNull);
        expect(lifecycle.marker(_activeSkinId), isNot(_activeInstallationId));
        expect(lifecycle.marker(_inactiveSkinId), isNotNull);
        expect(
          lifecycle.marker(_inactiveSkinId),
          isNot(_inactiveInstallationId),
        );
        expect(lifecycle.marker(_controlSkinId), _controlInstallationId);

        await lifecycle.signIn(unlinked);
        _expectStaleGrantRecord(lifecycle);

        final returned = await lifecycle.start();
        expect(await returned.account.currentAccountId(), _accountId);
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        final afterReturn = await lifecycle.publish(returned);
        expect(
          afterReturn['status'],
          403,
          reason:
              'LIFECYCLE_RED: an invalidated grant must prompt instead of '
              'publishing silently after restart and same-account return',
        );
        expect((afterReturn['body'] as Map)['code'], 'denied');
        expect(
          lifecycle.prompts,
          hasLength(2),
          reason: 'LIFECYCLE_RED: the bridge must prompt after invalidation',
        );
        expect(
          lifecycle.backend.shareRequests,
          hasLength(1),
          reason: 'LIFECYCLE_RED: denial after invalidation must not dispatch',
        );

        final newActiveInstallation = lifecycle.installationIdFor(
          returned,
          _activeSkinId,
        );
        final newInactiveInstallation = lifecycle.installationIdFor(
          returned,
          _inactiveSkinId,
        );
        expect(newActiveInstallation, isNotNull);
        expect(newActiveInstallation, isNot(_activeInstallationId));
        expect(newInactiveInstallation, isNotNull);
        expect(newInactiveInstallation, isNot(_inactiveInstallationId));
        expect(
          lifecycle.installationIdFor(returned, _controlSkinId),
          _controlInstallationId,
        );
        expect(
          await returned.grants.has(
            _activeSkinKey,
            newActiveInstallation!,
            _accountId,
          ),
          isFalse,
        );

        for (final skinId in <String>[
          _activeSkinId,
          _inactiveSkinId,
          _controlSkinId,
        ]) {
          final original = switch (skinId) {
            _activeSkinId => _activeInstallationId,
            _inactiveSkinId => _inactiveInstallationId,
            _ => _controlInstallationId,
          };
          expect(
            File('${lifecycle.webUIDir.path}/$skinId/index.html')
                .readAsStringSync(),
            '<html>$original</html>',
          );
          expect(
            returned.storage.getSkin(skinId)!.path,
            '${lifecycle.webUIDir.path}/$skinId',
          );
        }
        await _expectConsentUnchanged(lifecycle, consentRaw);
        _expectStaleGrantRecord(lifecycle);

        lifecycle.legacy.permanentlyFailingDeletes.remove(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.legacy.permanentlyFailingWrites.remove(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.now = lifecycle.now.add(const Duration(seconds: 11));
        await lifecycle.allowPersistently(returned);
        expect(
          await returned.grants.has(
            _activeSkinKey,
            newActiveInstallation,
            _accountId,
          ),
          isTrue,
        );

        lifecycle.promptChoice = ShotPublicationChoice.deny;
        final followUp = await lifecycle.publish(returned);
        expect(followUp['status'], 200);
        expect(followUp['body'], <String, Object?>{
          'shared': true,
          'url': _validUrl,
        });
        expect(lifecycle.prompts, hasLength(3));
        expect(lifecycle.backend.shareRequests, hasLength(3));

        final restarted = await lifecycle.start();
        final afterRestart = await lifecycle.publish(restarted);
        expect(afterRestart['status'], 200);
        expect(lifecycle.prompts, hasLength(3));
        expect(lifecycle.backend.shareRequests, hasLength(4));
        expect(
          lifecycle.installationIdFor(restarted, _activeSkinId),
          newActiveInstallation,
        );
        expect(
          lifecycle.installationIdFor(restarted, _inactiveSkinId),
          newInactiveInstallation,
        );
        expect(
          lifecycle.installationIdFor(restarted, _controlSkinId),
          _controlInstallationId,
        );
        final persisted =
            lifecycle.legacy.values[ShotPublicationGrantStore.storageKey]!;
        expect(persisted, isNot(contains(_activeInstallationId)));
        expect(persisted, isNot(contains(_inactiveInstallationId)));
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: failed grant deletion and overwrite during '
          'unlink leaked an unhandled error',
    );
  });

  test(
    'an unconfirmed clear with a failing installation identity revocation '
    'is logged as unconfirmed and retried on the next binding change',
    () async {
      final lifecycle = _Lifecycle();
      final logs = <LogRecord>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final subscription = Logger.root.onRecord.listen((record) {
        if (record.loggerName == 'ShotPublicationGrantLifecycle') {
          logs.add(record);
        }
      });
      addTearDown(() async {
        await subscription.cancel();
        Logger.root.level = previousLevel;
      });
      await _runLifecycle(
        lifecycle,
        () async {
          final first = await lifecycle.start();
          await lifecycle.signIn(first);
          await first.consent.write(
            _activeSkinKey,
            AccountConsentDecision.allowed,
          );
          final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
          await lifecycle.allowPersistently(first);

          lifecycle.legacy.permanentlyFailingDeletes.add(
            ShotPublicationGrantStore.storageKey,
          );
          lifecycle.legacy.permanentlyFailingWrites.add(
            ShotPublicationGrantStore.storageKey,
          );
          first.storage.debugInstallationIdRevoker = (file) async {
            throw FileSystemException('revocation unavailable', file.path);
          };
          await lifecycle.signOut(first);

          expect(
            lifecycle.marker(_activeSkinId),
            _activeInstallationId,
            reason:
                'a failed marker revocation must not be treated as a deleted '
                'identity',
          );
          expect(
            logs.any(
              (record) =>
                  record.level >= Level.WARNING &&
                  record.message.contains(
                    'not every publication installation identity could be '
                    'revoked',
                  ),
            ),
            isTrue,
          );
          expect(
            logs.any(
              (record) =>
                  record.level < Level.WARNING &&
                  record.message.contains(
                    'revoked the publication installation identities',
                  ),
            ),
            isFalse,
            reason: 'an unconfirmed invalidation must not be logged as success',
          );

          final unlinked = await lifecycle.start();
          expect(await unlinked.account.hasLinkedAccount(), isFalse);
          expect(lifecycle.marker(_activeSkinId), _activeInstallationId);
          await lifecycle.signIn(unlinked);
          expect(
            lifecycle.marker(_activeSkinId),
            isNull,
            reason:
                'a retry must re-check the raw on-disk identity marker and '
                'revoke it',
          );
          await _expectConsentUnchanged(lifecycle, consentRaw);
        },
        unhandledReason:
            'LIFECYCLE_UNHANDLED: double storage failure leaked an unhandled '
            'error',
      );
    },
  );

  test('OAuth identity refusal reset with failing grant deletion never '
      'silently authorizes publication after return', () async {
    final lifecycle = _Lifecycle();
    await _runLifecycle(
      lifecycle,
      () async {
        final first = await lifecycle.start();
        await lifecycle.signIn(first);
        await first.consent.write(
          _activeSkinKey,
          AccountConsentDecision.allowed,
        );
        final consentRaw = lifecycle.legacy.values['account_proxy_consent'];
        await lifecycle.allowPersistently(first);

        lifecycle.legacy.permanentlyFailingDeletes.add(
          ShotPublicationGrantStore.storageKey,
        );
        lifecycle.backend.bearerIdentityStatus = 401;
        expect(
          await first.account.verifyStoredCredentialsStatus(),
          DecentAccountStatus.unauthenticated,
        );
        await first.binding.settle();
        lifecycle.backend.bearerIdentityStatus = 200;

        final refused = await lifecycle.start();
        lifecycle.promptChoice = ShotPublicationChoice.deny;
        expect((await lifecycle.publish(refused))['status'], 412);
        expect(lifecycle.prompts, hasLength(1));

        await lifecycle.signIn(refused);

        final returned = await lifecycle.start();
        final afterReturn = await lifecycle.publish(returned);
        expect(
          afterReturn['status'],
          403,
          reason:
              'LIFECYCLE_RED: an invalidated grant after an identity reset '
              'must prompt instead of publishing silently',
        );
        expect((afterReturn['body'] as Map)['code'], 'denied');
        expect(lifecycle.prompts, hasLength(2));
        expect(lifecycle.backend.shareRequests, hasLength(1));
        expect(
          await returned.grants.has(
            _activeSkinKey,
            _activeInstallationId,
            _accountId,
          ),
          isFalse,
        );
        expect(lifecycle.marker(_activeSkinId), _activeInstallationId);
        await _expectConsentUnchanged(lifecycle, consentRaw);
      },
      unhandledReason:
          'LIFECYCLE_UNHANDLED: identity reset with failing grant deletion '
          'leaked an unhandled error',
    );
  });
}
