import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'mobile_oauth_browser_adapter.dart'
    show DecentLegacySecureStore, DecentOAuthSecureStore;

abstract class CredentialStore {
  Future<String?> read({required String key});

  Future<void> write({required String key, required String value});

  Future<void> delete({required String key});
}

/// Set once an account was linked through OAuth. From then on the legacy
/// credential is never used again, even if its removal could not be completed.
const String kDecentLegacyRetiredStoreKey = 'oauth_legacy_retired';

/// Versioned, token-free record that the stored OAuth session could neither be
/// invalidated nor removed. It lives in this independent legacy store, so a
/// later start can stop applying authority from the OAuth store even while that
/// store refuses every write and delete. Its presence alone quarantines; the
/// value is only a diagnostic and carries no credential.
const String kDecentOAuthQuarantineStoreKey = 'oauth_session_quarantine_v1';

const String kDecentOAuthQuarantineRecord = 'v1:quarantined';

/// Keys whose durability this store has to confirm with a native commit.
const Set<String> _durableMarkerKeys = <String>{
  kDecentLegacyRetiredStoreKey,
  kDecentOAuthQuarantineStoreKey,
};

/// The legacy retirement marker reached secure storage but is not durably
/// committed there.
class LegacyMarkerStorageException implements Exception {
  const LegacyMarkerStorageException();

  @override
  String toString() =>
      'LegacyMarkerStorageException: the legacy retirement marker is not '
      'durable';
}

const LegacyMarkerStorageException legacyMarkerNotDurable =
    LegacyMarkerStorageException();

class SecureCredentialStore implements CredentialStore {
  final FlutterSecureStorage _storage;
  final DecentLegacySecureStore? durableMarker;
  final TargetPlatform? _platformOverride;

  SecureCredentialStore({
    FlutterSecureStorage? storage,
    this.durableMarker,
    TargetPlatform? platform,
  }) : _storage =
           storage ??
           const FlutterSecureStorage(
             aOptions: AndroidOptions(migrateOnAlgorithmChange: true),
           ),
       _platformOverride = platform;

  static bool get _serialize => defaultTargetPlatform == TargetPlatform.windows;

  @override
  Future<String?> read({required String key}) => _serializedSecureStorageIo(
    () => _storage.read(key: key),
    serialize: _serialize,
  );

  @override
  Future<void> write({required String key, required String value}) async {
    await _serializedSecureStorageIo(
      () => _storage.write(key: key, value: value),
      serialize: _serialize,
    );
    await _commitMarker(key);
  }

  @override
  Future<void> delete({required String key}) async {
    await _serializedSecureStorageIo(
      () => _storage.delete(key: key),
      serialize: _serialize,
    );
    await _commitMarker(key);
  }

  /// A refusal, a throw or a stalled bridge fails closed instead of reporting
  /// the retirement or quarantine marker as stored.
  Future<void> _commitMarker(String key) async {
    if (!_durableMarkerKeys.contains(key)) return;
    final marker = durableMarker;
    if (marker == null) return;
    if ((_platformOverride ?? defaultTargetPlatform) !=
        TargetPlatform.android) {
      return;
    }
    if (!await marker.commit()) throw legacyMarkerNotDurable;
  }
}

/// Android shared-preferences namespace of the account OAuth session.
const String oauthSecureStorageNamespace = 'decaid_account_oauth';

/// Keychain service of the account OAuth session on Apple platforms.
const String oauthKeychainService = 'com.decentespresso.decaid.oauth';

const AndroidOptions oauthAndroidOptions = AndroidOptions(
  storageNamespace: oauthSecureStorageNamespace,
  resetOnError: false,
);

const IOSOptions oauthIosOptions = IOSOptions(
  accountName: oauthKeychainService,
  accessibility: KeychainAccessibility.first_unlock_this_device,
  synchronizable: false,
);

const MacOsOptions oauthMacOsOptions = MacOsOptions(
  accountName: oauthKeychainService,
  accessibility: KeychainAccessibility.first_unlock_this_device,
  synchronizable: false,
);

const FlutterSecureStorage _oauthSecureStorage = FlutterSecureStorage(
  aOptions: oauthAndroidOptions,
  iOptions: oauthIosOptions,
  mOptions: oauthMacOsOptions,
);

/// The OAuth session reached secure storage but is not durably committed there.
class OAuthStorageException implements Exception {
  const OAuthStorageException();

  @override
  String toString() =>
      'OAuthStorageException: the account session is not durably committed';
}

const OAuthStorageException oauthStorageNotDurable = OAuthStorageException();

/// Credential store of the account OAuth session.
///
/// Isolated from the legacy account and GitHub PAT storage, and durable only
/// after the platform confirms the write. On Android the plugin acknowledges a
/// write from its in-memory preferences map, so a separate native commit is
/// required; a refusal or a failed commit fails closed by throwing
/// [oauthStorageNotDurable] instead of pretending the session was stored.
class OAuthCredentialStore implements CredentialStore {
  OAuthCredentialStore({
    FlutterSecureStorage? storage,
    DecentOAuthSecureStore? nativeStore,
    TargetPlatform? platform,
  }) : _storage = storage ?? _oauthSecureStorage,
       _nativeStore = nativeStore ?? const DecentOAuthSecureStore(),
       _platformOverride = platform;

  final FlutterSecureStorage _storage;
  final DecentOAuthSecureStore _nativeStore;
  final TargetPlatform? _platformOverride;

  TargetPlatform get _effectivePlatform =>
      _platformOverride ?? defaultTargetPlatform;

  bool get _needsNativeCommit =>
      _effectivePlatform == TargetPlatform.android ||
      _effectivePlatform == TargetPlatform.iOS;

  @override
  Future<String?> read({required String key}) => _serializedSecureStorageIo(
    () => _storage.read(key: key),
    serialize: _effectivePlatform == TargetPlatform.windows,
  );

  @override
  Future<void> write({required String key, required String value}) async {
    await _serializedSecureStorageIo(
      () => _storage.write(key: key, value: value),
      serialize: _effectivePlatform == TargetPlatform.windows,
    );
    await _commit();
  }

  @override
  Future<void> delete({required String key}) async {
    await _serializedSecureStorageIo(
      () => _storage.delete(key: key),
      serialize: _effectivePlatform == TargetPlatform.windows,
    );
    await _commit();
  }

  Future<void> _commit() async {
    if (!_needsNativeCommit) return;
    if (!await _nativeStore.commit()) throw oauthStorageNotDurable;
  }
}

Future<void> _secureStorageIo = Future<void>.value();

Future<T> _serializedSecureStorageIo<T>(
  Future<T> Function() action, {
  required bool serialize,
}) {
  if (!serialize) return action();
  final run = _secureStorageIo.then((_) => action());
  _secureStorageIo = run.then((_) {}, onError: (Object _) {});
  return run;
}
