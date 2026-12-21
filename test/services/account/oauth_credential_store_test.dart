import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/main.dart'
    show
        composeDecentOAuthSession,
        decentAccountBaseUrl,
        decentCanonicalBaseUrl,
        decentOAuthActivationEnabled,
        decentOAuthLoopbackRedirect;
import 'package:reaprime/src/services/account/credential_store.dart';
import 'package:reaprime/src/services/account/credential_store_factory.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show kDecentLegacyRetirementPendingRecord;
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/services/account/development_identity.dart';
import 'package:reaprime/src/services/account/lazy_credential_store.dart';
import 'package:reaprime/src/services/account/mobile_oauth_browser_adapter.dart'
    show
        DecentLegacySecureStore,
        kDecentOAuthMobileRedirect,
        kDecentOAuthStoreChannelName,
        kDecentOAuthStoreNamespace;
import 'package:reaprime/src/services/github_credentials.dart'
    show GithubCredentialProvider;

import '../../helpers/macos_credential_environment.dart';

const String _storageChannelName =
    'plugins.it_nomads.com/flutter_secure_storage';
const String _legacyBackupRules =
    'android/app/src/main/res/xml/github_pat_backup_rules.xml';
const String _extractionRules =
    'android/app/src/main/res/xml/github_pat_data_extraction_rules.xml';

const Set<String> _expectedBackupExclusions = {
  'decaid_github_pat.xml',
  'decaid_account_oauth.xml',
  'decaid_account_oauth.xml.bak',
  'FlutterSecureKeyStorage:decaid_account_oauth.xml',
  'FlutterSecureKeyStorage:decaid_account_oauth.xml.bak',
  'FlutterSecureStorageConfiguration:decaid_account_oauth.xml',
  'FlutterSecureStorageConfiguration:decaid_account_oauth.xml.bak',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _SecurePlatform platform;

  setUp(() async {
    platform = _SecurePlatform();
    if (Platform.isMacOS) await setUpMacOSCredentialEnvironment();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    platform.uninstall();
  });

  Future<T> onAndroid<T>(Future<T> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      return await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  test('writes the OAuth session only into its isolated namespace', () async {
    await onAndroid(() async {
      final store = OAuthCredentialStore();

      await store.write(key: 'decent_oauth_session', value: 'envelope');

      expect(platform.values, {'decent_oauth_session': 'envelope'});
      final write = platform.storageCalls.single;
      expect(write.method, 'write');
      final arguments = write.arguments as Map;
      expect(arguments['key'], 'decent_oauth_session');
      final options = arguments['options'] as Map;
      expect(options['storageNamespace'], oauthSecureStorageNamespace);
      expect(options['resetOnError'], 'false');
      expect(options['sharedPreferencesName'], '');
      expect(options['preferencesKeyPrefix'], '');
      expect(oauthSecureStorageNamespace, kDecentOAuthStoreNamespace);
    });
  });

  test('commits only the fixed OAuth namespace after every write', () async {
    await onAndroid(() async {
      final store = OAuthCredentialStore();

      await store.write(key: 'k', value: 'v');
      await store.delete(key: 'k');

      expect(platform.commitCalls, hasLength(2));
      for (final call in platform.commitCalls) {
        expect(call.method, 'commit');
        expect(call.arguments, isNull);
      }
      expect(platform.legacyCommitCalls, isEmpty);
      expect(platform.values, isEmpty);
    });
  });

  test('a refused native commit is never acknowledged as stored', () async {
    await onAndroid(() async {
      final store = OAuthCredentialStore();
      platform.commitResult = false;

      await expectLater(
        store.write(key: 'decent_oauth_session', value: 'envelope'),
        throwsA(same(oauthStorageNotDurable)),
      );

      expect(platform.values['decent_oauth_session'], 'envelope');
      expect(platform.commitCalls, hasLength(1));
    });
  });

  test('a throwing commit bridge fails closed on write and delete', () async {
    await onAndroid(() async {
      final store = OAuthCredentialStore();
      platform.commitFailure = PlatformException(
        code: 'OAUTH_STORAGE',
        message: 'secret-storage-detail',
      );

      await expectLater(
        store.write(key: 'decent_oauth_session', value: 'envelope'),
        throwsA(same(oauthStorageNotDurable)),
      );
      await expectLater(
        store.delete(key: 'decent_oauth_session'),
        throwsA(same(oauthStorageNotDurable)),
      );
      expect(platform.values, isEmpty);
    });
  });

  test(
    'a missing commit bridge fails closed instead of assuming durability',
    () async {
      await onAndroid(() async {
        platform.uninstallCommitChannel();
        final store = OAuthCredentialStore();

        await expectLater(
          store.write(key: 'decent_oauth_session', value: 'envelope'),
          throwsA(same(oauthStorageNotDurable)),
        );
      });
    },
  );

  test(
    'desktop platforms do not require the Android commit handshake',
    () async {
      PlatformException? failure;
      for (final target in const [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          final store = OAuthCredentialStore(platform: target);
          await store.write(key: 'k', value: 'v');
          await store.delete(key: 'k');
        } on PlatformException catch (error) {
          failure = error;
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
        expect(failure, isNull);
        expect(platform.commitCalls, isEmpty);
      }
    },
  );

  test(
    'drops a stale value from a refused delete instead of confirming it',
    () async {
      await onAndroid(() async {
        final store = OAuthCredentialStore();
        await store.write(key: 'k', value: 'v');
        platform.calls.clear();
        platform.commitResult = false;

        await expectLater(
          store.delete(key: 'k'),
          throwsA(same(oauthStorageNotDurable)),
        );

        expect(platform.values, isEmpty);
        expect(platform.storageCalls.map((call) => call.method), ['delete']);
      });
    },
  );

  test('Apple options are device-only, non-synchronizing and isolated', () {
    for (final options in [oauthIosOptions, oauthMacOsOptions]) {
      expect(options.accountName, oauthKeychainService);
      expect(
        options.accessibility,
        KeychainAccessibility.first_unlock_this_device,
      );
      expect(options.synchronizable, isFalse);
      expect(options.toMap()['accountName'], oauthKeychainService);
      expect(
        options.toMap()['accessibility'],
        KeychainAccessibility.first_unlock_this_device.name,
      );
      expect(options.toMap()['synchronizable'], 'false');
    }
    expect(oauthMacOsOptions.usesDataProtectionKeychain, isTrue);
    expect(oauthIosOptions.accountName, isNot(oauthSecureStorageNamespace));
    expect(
      oauthAndroidOptions.toMap()['storageNamespace'],
      oauthSecureStorageNamespace,
    );
    expect(oauthAndroidOptions.toMap()['resetOnError'], 'false');
  });

  test(
    'the legacy account store keeps its own options and namespace',
    () async {
      await onAndroid(() async {
        final legacy = SecureCredentialStore();

        await legacy.write(key: 'email', value: 'customer@example.com');

        final options =
            (platform.storageCalls.single.arguments as Map)['options'];
        expect((options as Map)['storageNamespace'], '');
        expect(options['sharedPreferencesName'], '');
        expect(options['migrateOnAlgorithmChange'], 'true');
        expect(options['storageNamespace'], isNot(oauthSecureStorageNamespace));
        expect(platform.commitCalls, isEmpty);
        expect(platform.legacyCommitCalls, isEmpty);
      });
    },
  );

  group('legacy retirement marker durability', () {
    SecureCredentialStore markerStore({Duration? timeout}) =>
        SecureCredentialStore(
          durableMarker: timeout == null
              ? const DecentLegacySecureStore()
              : DecentLegacySecureStore(timeout: timeout),
          platform: TargetPlatform.android,
        );

    test('a marker write is durable only after the native commit', () async {
      final store = markerStore();
      final hold = platform.legacyCommitHold = Completer<void>();
      var durable = false;

      final pending = store
          .write(
            key: kDecentLegacyRetiredStoreKey,
            value: kDecentLegacyRetirementPendingRecord,
          )
          .then((_) => durable = true);
      await pumpEventQueue();

      expect(durable, isFalse);
      expect(platform.started, ['write', 'commitLegacy']);
      hold.complete();
      await pending;
      expect(durable, isTrue);
      expect(platform.legacyCommitCalls.single.arguments, isNull);
    });

    test('a marker delete is durable only after the native commit', () async {
      final store = markerStore();
      await store.write(key: kDecentLegacyRetiredStoreKey, value: '1');
      platform.calls.clear();
      platform.started.clear();
      final hold = platform.legacyCommitHold = Completer<void>();
      var finished = false;

      final pending = store
          .delete(key: kDecentLegacyRetiredStoreKey)
          .then((_) => finished = true);
      await pumpEventQueue();

      expect(finished, isFalse);
      expect(platform.started, ['delete', 'commitLegacy']);
      hold.complete();
      await pending;
      expect(finished, isTrue);
      expect(platform.values, isEmpty);
    });

    test('a refused native commit is never acknowledged as durable', () async {
      final store = markerStore();
      platform.legacyCommitResult = false;

      await expectLater(
        store.write(
          key: kDecentLegacyRetiredStoreKey,
          value: kDecentLegacyRetirementPendingRecord,
        ),
        throwsA(same(legacyMarkerNotDurable)),
      );
      expect(
        platform.values[kDecentLegacyRetiredStoreKey],
        isNotNull,
        reason: 'the plugin reports the value from memory before the commit',
      );

      await expectLater(
        store.delete(key: kDecentLegacyRetiredStoreKey),
        throwsA(same(legacyMarkerNotDurable)),
      );
      expect(platform.legacyCommitCalls, hasLength(2));
    });

    test('a throwing commit bridge fails closed without its message', () async {
      final store = markerStore();
      platform.legacyCommitFailure = PlatformException(
        code: 'LEGACY_STORAGE',
        message: 'secret-storage-detail',
      );

      await expectLater(
        store.write(key: kDecentLegacyRetiredStoreKey, value: '1'),
        throwsA(same(legacyMarkerNotDurable)),
      );
      await expectLater(
        store.delete(key: kDecentLegacyRetiredStoreKey),
        throwsA(same(legacyMarkerNotDurable)),
      );
      expect(legacyMarkerNotDurable.toString(), isNot(contains('secret')));
    });

    test('a missing commit bridge fails closed', () async {
      platform.uninstallCommitChannel();

      await expectLater(
        markerStore().write(key: kDecentLegacyRetiredStoreKey, value: '1'),
        throwsA(same(legacyMarkerNotDurable)),
      );
    });

    test('a stalled commit bridge is refused, not assumed durable', () async {
      final store = markerStore(timeout: const Duration(milliseconds: 50));
      platform.legacyCommitHold = Completer<void>();

      await expectLater(
        store.write(key: kDecentLegacyRetiredStoreKey, value: '1'),
        throwsA(same(legacyMarkerNotDurable)),
      );
    });

    test(
      'the quarantine marker is durable only after the native commit',
      () async {
        final store = markerStore();
        final hold = platform.legacyCommitHold = Completer<void>();
        var durable = false;

        final pending = store
            .write(key: kDecentOAuthQuarantineStoreKey, value: 'v1:quarantined')
            .then((_) => durable = true);
        await pumpEventQueue();

        expect(durable, isFalse);
        expect(platform.started, ['write', 'commitLegacy']);
        hold.complete();
        await pending;
        expect(durable, isTrue);
        expect(platform.legacyCommitCalls.single.arguments, isNull);

        platform.calls.clear();
        platform.started.clear();
        await store.delete(key: kDecentOAuthQuarantineStoreKey);
        expect(platform.started, ['delete', 'commitLegacy']);
        expect(platform.values, isEmpty);
      },
    );

    test(
      'a refused quarantine commit is never acknowledged as durable',
      () async {
        final store = markerStore();
        platform.legacyCommitResult = false;

        await expectLater(
          store.write(
            key: kDecentOAuthQuarantineStoreKey,
            value: kDecentOAuthQuarantineRecord,
          ),
          throwsA(same(legacyMarkerNotDurable)),
        );
        expect(platform.values[kDecentOAuthQuarantineStoreKey], isNotNull);

        await expectLater(
          store.delete(key: kDecentOAuthQuarantineStoreKey),
          throwsA(same(legacyMarkerNotDurable)),
        );
        expect(platform.legacyCommitCalls, hasLength(2));
      },
    );

    test('ordinary legacy operations never use the commit bridge', () async {
      final store = markerStore();
      await store.read(key: kDecentLegacyRetiredStoreKey);
      for (final key in const <String>[
        'email',
        'password',
        'registered_machines',
        'identity_mappings',
        'account_consent',
        GithubCredentialProvider.storageKey,
      ]) {
        await store.write(key: key, value: 'value');
        await store.delete(key: key);
      }

      expect(platform.legacyCommitCalls, isEmpty);
      expect(platform.commitCalls, isEmpty);
    });

    test('other platforms never require the legacy commit handshake', () async {
      for (final target in const <TargetPlatform>[
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        final store = SecureCredentialStore(
          durableMarker: const DecentLegacySecureStore(),
          platform: target,
        );
        await store.write(key: kDecentLegacyRetiredStoreKey, value: '1');
        await store.delete(key: kDecentLegacyRetiredStoreKey);
      }

      expect(platform.legacyCommitCalls, isEmpty);
    });

    test(
      'only the Android production legacy store wires the legacy commit',
      () {
        final factory = File(
          'lib/src/services/account/credential_store_factory.dart',
        ).readAsStringSync();
        final legacy = factory.substring(
          factory.indexOf('_createProductionCredentialStore() async {'),
        );

        expect(
          RegExp(r'durableMarker: const DecentLegacySecureStore\(\)')
              .allMatches(factory)
              .length,
          1,
        );
        expect(legacy, contains('if (Platform.isAndroid) {'));
        expect(
          legacy.indexOf('Platform.isAndroid'),
          lessThan(legacy.indexOf('durableMarker')),
        );
        expect(
          legacy.substring(legacy.indexOf('durableMarker')),
          contains('return SecureCredentialStore();'),
        );
        expect(factory, contains('return OAuthCredentialStore();'));
      },
    );
  });

  test('the OAuth factory uses isolated encrypted storage on macOS', () async {
    final expectedStore = Platform.isMacOS
        ? isA<LazyCredentialStore>()
        : isA<OAuthCredentialStore>();
    final production = await createOAuthCredentialStore();
    expect(production, expectedStore);

    final development = await createOAuthCredentialStore(
      developmentIdentity: true,
    );
    if (developmentIdentityEnabled) {
      expect(development, isA<InMemoryCredentialStore>());
    } else {
      expect(development, expectedStore);
    }

    final injected = InMemoryCredentialStore();
    expect(
      await createOAuthCredentialStore(
        productionStoreFactory: () async => injected,
      ),
      same(injected),
    );

    final store = File('lib/src/services/account/credential_store.dart')
        .readAsStringSync();
    for (final forbidden in const [
      'File(',
      'RandomAccessFile',
      'writeAsBytes',
      'EncryptedCredentialStore',
    ]) {
      expect(store, isNot(contains(forbidden)), reason: forbidden);
    }
  });

  test(
    'a failed commit reaches the session provider as a storage failure',
    () async {
      await onAndroid(() async {
        platform.commitResult = false;
        final provider = DecentOAuthSessionProvider(
          client: DecentOAuthClient(
            httpClient: MockClient((_) async => http.Response('', 500)),
            browserAdapter: _NoBrowser(),
            redirectUri: decentOAuthLoopbackRedirect,
          ),
          credentialStore: OAuthCredentialStore(),
        );
        addTearDown(provider.dispose);

        await expectLater(
          provider.install(
            DecentOAuthSession(
              tokens: OAuthTokenPair(
                accessToken: 'access-token',
                refreshToken: 'refresh-token',
                expiresAt: DateTime.now().add(const Duration(hours: 1)),
              ),
              identity: const DecentAccountIdentity(accountId: 'account-1'),
            ),
          ),
          throwsA(
            isA<DecentOAuthSessionException>().having(
              (error) => error.kind,
              'kind',
              DecentOAuthSessionErrorKind.storageFailure,
            ),
          ),
        );
        expect(provider.snapshot.hasSession, isFalse);
      });
    },
  );

  test(
    'serializes Windows secure-storage writes across store instances',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final hold = Completer<void>();
        platform.hold = hold;
        final first = OAuthCredentialStore();
        final second = OAuthCredentialStore();

        final pending = first.write(key: 'a', value: '1');
        await pumpEventQueue();
        expect(platform.started, ['write']);

        final queued = second.write(key: 'b', value: '2');
        await pumpEventQueue();
        expect(platform.started, ['write']);

        platform.hold = null;
        hold.complete();
        await Future.wait([pending, queued]);
        expect(platform.started, ['write', 'write']);
        expect(platform.values, {'a': '1', 'b': '2'});
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('leaves non-Windows secure-storage calls concurrent', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      final hold = Completer<void>();
      platform.hold = hold;
      final first = OAuthCredentialStore();
      final second = OAuthCredentialStore();

      final pending = first.write(key: 'a', value: '1');
      await pumpEventQueue();
      expect(platform.started, ['write']);

      final concurrent = second.write(key: 'b', value: '2');
      await pumpEventQueue();
      expect(platform.started, ['write', 'write']);

      platform.hold = null;
      hold.complete();
      await Future.wait([pending, concurrent]);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('production composition builds the enabled OAuth session', () async {
    expect(decentOAuthActivationEnabled, isTrue);

    final composed = await composeDecentOAuthSession(
      developmentIdentity: false,
    );
    addTearDown(() => composed?.session.dispose());

    expect(composed, isNotNull);
    expect(composed!.client, isA<DecentOAuthClient>());
    expect(composed.session, isA<DecentOAuthSessionProvider>());
    expect(composed.session.snapshot.state, DecentOAuthSessionState.absent);
    expect(
      platform.storageCalls.map(
        (call) => (call.arguments as Map)['key'] as String,
      ),
      Platform.isMacOS
          ? <String>[]
          : [kDecentOAuthSessionStagedStoreKey, kDecentOAuthSessionStoreKey],
    );
    expect(platform.commitCalls, isEmpty);
    expect(platform.legacyCommitCalls, isEmpty);
    expect(platform.values, isEmpty);
  });

  test(
    'development identity composes no OAuth session or store access',
    () async {
      final composed = await composeDecentOAuthSession(
        developmentIdentity: true,
      );

      expect(composed, isNull);
      expect(platform.calls, isEmpty);
    },
  );

  test(
    'composition uses the registered mobile scheme and exact loopback URI',
    () async {
      final source = File('lib/main.dart').readAsStringSync();

      expect(
        source,
        contains('MobileOAuthBrowserAdapter(redirectUri: redirectUri)'),
      );
      expect(
        source,
        contains('LoopbackOAuthBrowserAdapter(redirectUri: redirectUri)'),
      );
      expect(source, contains('originReachable: isDecentOAuthOriginReachable'));
      expect(source, contains('quarantine: quarantineStore'));
      expect(
        RegExp(
          r'composeDecentOAuthSession\(\s*developmentIdentity: '
          r'useDevelopmentIdentity,\s*quarantineStore: credentialStore,',
        ).hasMatch(source),
        isTrue,
        reason: 'the quarantine guard uses the bootstrap legacy store instance',
      );
      final compose = source.substring(
        source.indexOf(
          'Future<DecentOAuthComposition?> composeDecentOAuthSession',
        ),
      );
      expect(
        compose.indexOf('decentOAuthActivationEnabled'),
        lessThan(compose.indexOf('createOAuthCredentialStore')),
        reason: 'a gate-off start touches neither store',
      );
      expect(
        kDecentOAuthMobileRedirect.toString(),
        'com.decentespresso.decaid:/oauth2redirect',
      );
      expect(
        decentOAuthLoopbackRedirect.toString(),
        'http://127.0.0.1:8721/callback',
      );
      expect(decentCanonicalBaseUrl, 'https://decentespresso.com');
      expect(decentAccountBaseUrl, decentCanonicalBaseUrl);
      expect(
        RegExp(
          r'String get decentAccountBaseUrl =>\s*'
          r'kDebugMode \? _decentBaseUrlOverride : decentCanonicalBaseUrl;',
        ).hasMatch(source),
        isTrue,
      );
      expect(
        RegExp(r'Future<bool> isDecentOAuthOriginReachable\(\)')
            .hasMatch(source),
        isTrue,
      );
      final probe = source.substring(
        source.indexOf('Future<bool> isDecentOAuthOriginReachable()'),
      );
      expect(probe, isNot(contains('header')));
      expect(probe, contains('decentOAuthReachabilityTimeout'));
    },
  );

  test('backup and transfer rules exclude only PAT and OAuth preferences', () {
    final legacy = File(_legacyBackupRules).readAsStringSync();
    final extraction = File(_extractionRules).readAsStringSync();

    expect(_exclusionsIn(legacy), _expectedBackupExclusions);
    expect(_exclusionsIn(legacy), hasLength(_expectedBackupExclusions.length));
    for (final section in ['cloud-backup', 'device-transfer']) {
      final rules = _section(extraction, section);
      expect(_exclusionsIn(rules), _expectedBackupExclusions, reason: section);
      expect(_exclusionsIn(rules), hasLength(_expectedBackupExclusions.length));
    }
    expect(
      RegExp(r'<exclude\b').allMatches(legacy).length,
      RegExp(r'<exclude domain="sharedpref"').allMatches(legacy).length,
    );
    expect(
      RegExp(r'<exclude\b').allMatches(extraction).length,
      RegExp(r'<exclude domain="sharedpref"').allMatches(extraction).length,
    );
  });

  test('the account backup schema carries no secure-storage source', () {
    final backupSource = File(
      'lib/src/services/webserver/data_export/backup_data_sources.dart',
    ).readAsStringSync();
    final backup = backupSource.toLowerCase();
    for (final forbidden in const [
      'credential',
      'secure',
      'oauth',
      'password',
      'token',
    ]) {
      expect(backup, isNot(contains(forbidden)), reason: forbidden);
    }
    expect(RegExp(r'final PageCursor<').allMatches(backupSource).length, 4);
    expect(
      RegExp(r'final PageCursor<').allMatches(backupSource).length,
      RegExp(r'required this\.page').allMatches(backupSource).length,
    );

    final supportPackage = File('lib/src/services/export/support_package.dart')
        .readAsStringSync()
        .toLowerCase();
    for (final forbidden in const [
      'flutter_secure_storage',
      'credential_store',
      'oauth',
      'decaid_account',
    ]) {
      expect(supportPackage, isNot(contains(forbidden)), reason: forbidden);
    }
    expect(supportPackage, contains("'manifest.txt'"));
  });
}

Set<String> _exclusionsIn(String xml) =>
    RegExp(r'<exclude domain="sharedpref" path="([^"]+)" />')
        .allMatches(xml)
        .map((match) => match.group(1)!)
        .toSet();

String _section(String xml, String name) {
  final match = RegExp('<$name>([\\s\\S]*?)</$name>').firstMatch(xml);
  expect(match, isNotNull, reason: 'missing $name section');
  return match!.group(1)!;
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

class _SecurePlatform {
  _SecurePlatform() {
    _messenger.setMockMethodCallHandler(_storage, _handleStorage);
    _messenger.setMockMethodCallHandler(_commitChannel, _handleStoreChannel);
  }

  static const MethodChannel _storage = MethodChannel(_storageChannelName);
  static const MethodChannel _commitChannel = MethodChannel(
    kDecentOAuthStoreChannelName,
  );

  final TestDefaultBinaryMessenger _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final List<MethodCall> calls = [];
  final List<String> started = [];
  final Map<String, String> values = {};
  bool commitResult = true;
  PlatformException? commitFailure;
  bool legacyCommitResult = true;
  PlatformException? legacyCommitFailure;
  Completer<void>? legacyCommitHold;
  Completer<void>? hold;

  List<MethodCall> get storageCalls =>
      calls.where((call) => !call.method.startsWith('commit')).toList();

  List<MethodCall> get commitCalls =>
      calls.where((call) => call.method == 'commit').toList();

  List<MethodCall> get legacyCommitCalls =>
      calls.where((call) => call.method == 'commitLegacy').toList();

  void uninstallCommitChannel() {
    _messenger.setMockMethodCallHandler(_commitChannel, null);
  }

  void uninstall() {
    _messenger.setMockMethodCallHandler(_storage, null);
    _messenger.setMockMethodCallHandler(_commitChannel, null);
  }

  Future<Object?> _handleStorage(MethodCall call) async {
    calls.add(call);
    started.add(call.method);
    final hold = this.hold;
    if (hold != null) await hold.future;
    final arguments = (call.arguments as Map).cast<Object?, Object?>();
    final key = arguments['key'] as String?;
    switch (call.method) {
      case 'write':
        values[key!] = arguments['value'] as String;
        return null;
      case 'read':
        return values[key];
      case 'delete':
        values.remove(key);
        return null;
      case 'containsKey':
        return values.containsKey(key);
      case 'readAll':
        return Map<String, String>.of(values);
      case 'deleteAll':
        values.clear();
        return null;
      case 'isProtectedDataAvailable':
        return true;
    }
    return null;
  }

  Future<Object?> _handleStoreChannel(MethodCall call) async {
    switch (call.method) {
      case 'commit':
        return _handleCommit(call);
      case 'commitLegacy':
        return _handleLegacyCommit(call);
    }
    return null;
  }

  Future<Object?> _handleCommit(MethodCall call) async {
    calls.add(call);
    started.add(call.method);
    final failure = commitFailure;
    if (failure != null) throw failure;
    return commitResult;
  }

  Future<Object?> _handleLegacyCommit(MethodCall call) async {
    calls.add(call);
    started.add(call.method);
    final pending = legacyCommitHold;
    if (pending != null) await pending.future;
    final failure = legacyCommitFailure;
    if (failure != null) throw failure;
    return legacyCommitResult;
  }
}
