import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/account/credential_store.dart';
import 'package:reaprime/src/services/account/credential_store_factory.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/services/account/encrypted_credential_store.dart';
import 'package:reaprime/src/services/account/macos_oauth_credential_store.dart';
import 'package:reaprime/src/services/github_credential_store.dart';

import '../../helpers/macos_credential_environment.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    directory = await setUpMacOSCredentialEnvironment();
  });

  MacOSOAuthCredentialStore store({String guid = 'test-machine-a'}) =>
      MacOSOAuthCredentialStore(
        systemGuid: guid,
        supportDirectory: directory.path,
      );

  DecentOAuthSessionProvider provider(CredentialStore credentials) {
    final client = MockClient((_) async => http.Response('', 500));
    final session = DecentOAuthSessionProvider(
      client: DecentOAuthClient(
        httpClient: client,
        browserAdapter: _NoBrowser(),
        redirectUri: Uri.parse('http://127.0.0.1:8721/oauth/callback'),
      ),
      credentialStore: credentials,
    );
    addTearDown(session.dispose);
    addTearDown(client.close);
    return session;
  }

  test(
    'the production macOS factory persists without Keychain access',
    () async {
      if (!Platform.isMacOS) {
        markTestSkipped('production platform selection requires macOS');
        return;
      }
      final first = await createOAuthCredentialStore();
      await first.write(
        key: kDecentOAuthSessionStoreKey,
        value: 'session-value',
      );
      final second = await createOAuthCredentialStore();
      expect(
        await second.read(key: kDecentOAuthSessionStoreKey),
        'session-value',
      );
      expect(
        File(p.join(directory.path, oauthMacOSFileName)).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(directory.path, 'secure_storage_v1.dat')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(directory.path, githubPatFileName)).existsSync(),
        isFalse,
      );
      await second.delete(key: kDecentOAuthSessionStoreKey);
      expect(await first.read(key: kDecentOAuthSessionStoreKey), isNull);
    },
  );

  test('installed sessions and sign-out survive provider recreation', () async {
    final first = provider(store());
    await first.install(
      DecentOAuthSession(
        tokens: OAuthTokenPair(
          accessToken: 'access-canary',
          refreshToken: 'refresh-canary',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
        identity: const DecentAccountIdentity(accountId: 'account-a'),
      ),
    );
    expect(first.snapshot.state, DecentOAuthSessionState.active);
    final file = File(p.join(directory.path, oauthMacOSFileName));
    final ciphertext = utf8.decode(
      await file.readAsBytes(),
      allowMalformed: true,
    );
    expect(ciphertext, isNot(contains('access-canary')));
    expect(ciphertext, isNot(contains('refresh-canary')));
    expect((await file.stat()).mode & 0x1ff, 0x180);

    final restarted = provider(store());
    expect((await restarted.load()).state, DecentOAuthSessionState.active);
    expect(restarted.snapshot.identity?.accountId, 'account-a');
    await restarted.signOut();
    final afterSignOut = provider(store());
    expect(
      (await afterSignOut.load()).state,
      DecentOAuthSessionState.signedOut,
    );
  });

  test('OAuth does not modify legacy credentials or GitHub PATs', () async {
    final legacyPath = p.join(directory.path, 'secure_storage_v1.dat');
    final legacyKey = sha256
        .convert(utf8.encode('test-machine-anet.tadel.reaprime'))
        .bytes;
    final legacy = EncryptedCredentialStore(
      keyBytes: legacyKey,
      blob: FileBlobStore(legacyPath),
    );
    final github = GithubPatFileCredentialStore(
      systemGuid: 'test-machine-a',
      supportDirectory: directory.path,
    );
    await legacy.write(key: 'password', value: 'legacy-canary');
    await github.write(key: 'pat', value: 'github-canary');
    final legacyBytes = await File(legacyPath).readAsBytes();
    final githubFile = File(p.join(directory.path, githubPatFileName));
    final githubBytes = await githubFile.readAsBytes();

    final oauth = store();
    await oauth.write(key: kDecentOAuthSessionStoreKey, value: 'oauth-canary');
    expect(await oauth.read(key: 'password'), isNull);
    expect(await oauth.read(key: 'pat'), isNull);
    final wrongPurpose = EncryptedCredentialStore(
      keyBytes: legacyKey,
      blob: FileBlobStore(p.join(directory.path, oauthMacOSFileName)),
      strict: true,
    );
    await expectLater(
      wrongPurpose.read(key: kDecentOAuthSessionStoreKey),
      throwsA(isA<EncryptedCredentialStoreException>()),
    );
    await oauth.delete(key: kDecentOAuthSessionStoreKey);
    expect(await File(legacyPath).readAsBytes(), legacyBytes);
    expect(await githubFile.readAsBytes(), githubBytes);
  });

  test('a different machine cannot read the stored session', () async {
    await store().write(
      key: kDecentOAuthSessionStoreKey,
      value: 'session-canary',
    );
    await expectLater(
      store(guid: 'test-machine-b').read(key: kDecentOAuthSessionStoreKey),
      throwsA(isA<EncryptedCredentialStoreException>()),
    );
  });

  test('a missing machine identity is never replaced with a common key', () {
    expect(
      () => store(guid: ''),
      throwsA(isA<EncryptedCredentialStoreException>()),
    );
    expect(
      () => store(guid: '   '),
      throwsA(isA<EncryptedCredentialStoreException>()),
    );
  });
}

class _NoBrowser implements OAuthBrowserAdapter {
  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async => null;

  @override
  Future<void> close() async {}
}
