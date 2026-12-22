import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

import 'credential_store.dart';
import 'decent_oauth_client.dart';
import 'decent_oauth_session_provider.dart';
import 'registered_decent_machine.dart';

export 'credential_store.dart'
    show CredentialStore, kDecentLegacyRetiredStoreKey;

/// Machine cache owned by a session that the OAuth client verified.
const String kDecentOAuthMachinesStoreKey = 'oauth_registered_machines';

/// Identity-mapping cache owned by a verified OAuth session.
const String kDecentOAuthMappingsStoreKey = 'oauth_identity_mappings';

/// Value of [kDecentLegacyRetiredStoreKey] while an OAuth install is being
/// committed. It carries no credential and blocks the legacy credential with
/// the OAuth gate off as well; any other stored value means retired.
const String kDecentLegacyRetirementPendingRecord = 'v1:pending';

/// Result of an explicit interactive sign-in.
enum DecentSignInOutcome {
  /// A session was installed and no other account was linked before.
  signedIn,

  /// A session for the same verified account replaced a legacy session whose
  /// credential is retired after the migration.
  migratedLegacyAccount,

  /// A session was installed but legacy account state survived the cleanup, so
  /// the migration is not complete. The cleanup is retried on every start.
  signedInWithPendingLegacyCleanup,

  /// The user cancelled; nothing changed.
  cancelled,

  /// A different verified account is still linked; the caller has to switch
  /// explicitly, which never reuses the previous account's state.
  differentAccount,

  /// The linked legacy account could not be verified, so nothing changed.
  identityUnverifiable,
}

/// Whether a form may still offer the legacy email/password sign-in.
enum DecentLegacySignInAvailability {
  /// No retirement marker was found, so the stored legacy credential is the
  /// same credential an older build would use.
  available,

  /// A durable marker records that this account was linked through OAuth, or
  /// that such an install is still being committed.
  retired,

  /// The marker could not be read, so nothing about the legacy credential can
  /// be trusted.
  unverified,
}

enum DecentWebsiteSignOut { notNeeded, opened, unavailable }

/// How this process authenticates against the account API right now.
enum _AccountAuth { legacy, oauth, none }

/// State of the durable marker that retires the legacy credential.
enum _LegacyRetirement { absent, pending, retired, unknown }

typedef _CacheScope = ({String key, String account});

class _LegacyCredentialUnreadable implements Exception {
  const _LegacyCredentialUnreadable();
}

List<String> parseSerialNumbers(String body) =>
    parseRegisteredMachines(body).map((m) => m.serial).toList();

class _IdentityMapping {
  final String transportType;
  final String deviceId;
  final String serial;

  const _IdentityMapping({
    required this.transportType,
    required this.deviceId,
    required this.serial,
  });

  Map<String, dynamic> toJson() => {
    'transportType': transportType,
    'deviceId': deviceId,
    'serial': serial,
  };

  factory _IdentityMapping.fromJson(Map<String, dynamic> json) =>
      _IdentityMapping(
        transportType: json['transportType'] as String,
        deviceId: json['deviceId'] as String,
        serial: json['serial'] as String,
      );
}

enum DecentAccountStatus { authenticated, unauthenticated, indeterminate }

class SupportMessageReceipt {
  final String? messageId;

  const SupportMessageReceipt({this.messageId});
}

class DecentAccountService {
  static const bool kEnableSerialVerification = true;
  static const int _maxSupportIdLength = 256;

  static const String _registeredMachinesKey = 'registered_machines';
  static const String _identityMappingsKey = 'identity_mappings';

  final http.Client _httpClient;
  final CredentialStore _store;
  final DecentOAuthClient? _oauthClient;
  final DecentOAuthSessionProvider? _oauth;
  final String baseUrl;
  final Duration retryInterval;
  final Logger _log = Logger('DecentAccount');

  bool? _authenticated;
  Future<bool>? _validationFuture;
  DateTime? _cooldownUntil;
  int _authGeneration = 0;
  int _oauthTerminalGeneration = -1;
  int _signInAttempt = 0;
  int? _cacheStagedBy;
  Future<void> _accountWriteLock = Future.value();

  List<RegisteredDecentMachine> _machines = const [];
  List<_IdentityMapping> _mappings = const [];
  bool _cacheLoaded = false;
  bool _machineCacheLoadFailed = false;
  bool _mappingCacheLoadFailed = false;
  bool _hasLinkedAccount = false;
  bool _linkedAccountKnown = false;
  bool _machinesRefreshed = false;
  _LegacyRetirement _legacyRetirement = _LegacyRetirement.unknown;
  bool _pendingRetirementAcknowledged = false;
  bool _legacyCleanupPending = false;
  Object? _legacyRetirementFailure;
  Future<void>? _legacyRetirementProbe;
  Future<void>? _refreshFuture;
  Completer<void> _refreshChanged = Completer<void>();
  final StreamController<void> _identityAuthorityChanges =
      StreamController<void>.broadcast(sync: true);
  final StreamController<void> _accountBindingChanges =
      StreamController<void>.broadcast(sync: true);

  DecentAccountService({
    required this._httpClient,
    required CredentialStore credentialStore,
    this.baseUrl = "https://decentespresso.com",
    this.retryInterval = const Duration(seconds: 30),
    DecentOAuthClient? oauthClient,
    DecentOAuthSessionProvider? oauthSessionProvider,
  }) : _store = credentialStore,
       _oauthClient = oauthClient,
       _oauth = oauthSessionProvider,
       assert(
         (oauthClient == null) == (oauthSessionProvider == null),
         'OAuth needs both the client and the session provider',
       );

  /// True when an OAuth client and session provider were injected. Without
  /// them every path keeps its legacy email/password behaviour.
  bool get oauthEnabled => _oauthClient != null && _oauth != null;

  DecentOAuthSessionSnapshot? get _oauthSnapshot => _oauth?.snapshot;

  bool get _oauthUsable {
    final state = _oauthSnapshot?.state;
    return state == DecentOAuthSessionState.active ||
        state == DecentOAuthSessionState.renewalUnavailable;
  }

  bool get _oauthBlocksLegacy {
    final state = _oauthSnapshot?.state;
    return state == DecentOAuthSessionState.reauthenticationRequired ||
        state == DecentOAuthSessionState.signedOut;
  }

  /// A session that was signed in through OAuth is the only credential that is
  /// ever used afterwards; a legacy credential is only authoritative while no
  /// OAuth session exists and the durable retirement marker is verified absent.
  /// The marker is honoured with the OAuth gate off as well, so a build without
  /// the browser flow can never fall back to a retired Basic credential.
  _AccountAuth get _authMode {
    if (_oauthUsable) return _AccountAuth.oauth;
    if (_legacyRetirement != _LegacyRetirement.absent) return _AccountAuth.none;
    if (!oauthEnabled) return _AccountAuth.legacy;
    if (_oauthBlocksLegacy) return _AccountAuth.none;
    return _AccountAuth.legacy;
  }

  bool get _legacyUsable => _legacyRetirement == _LegacyRetirement.absent;

  /// Whether the stored legacy credential may still prove the previous
  /// identity during an explicit sign-in.
  ///
  /// Only a demonstrably unmigrated install qualifies. A retired, pending or
  /// unreadable marker means the Basic pair is never read or dispatched again,
  /// and an OAuth session keeps its own identity binding instead.
  bool get _legacyProofAllowed =>
      _legacyRetirementFailure == null && _authMode == _AccountAuth.legacy;

  /// True while legacy account state survived a completed OAuth install.
  bool get legacyCleanupPending => _legacyCleanupPending;

  Stream<void> get identityAuthorityChanges => _identityAuthorityChanges.stream;

  /// Emits synchronously when the linked account identity changes: unlink,
  /// replacement, return after unlink, or a security reset of the account
  /// session. Unlike [identityAuthorityChanges], routine machine-cache
  /// refreshes do not emit here. Listeners must invalidate synchronously
  /// before awaiting anything.
  Stream<void> get accountBindingChanges => _accountBindingChanges.stream;

  int get authenticationGeneration => _authGeneration;

  void _notifyIdentityAuthorityChanged() {
    _identityAuthorityChanges.add(null);
  }

  void _notifyAccountBindingChanged() {
    if (!_accountBindingChanges.isClosed) _accountBindingChanges.add(null);
  }

  Future<void> initialize() async {
    await _ensureLegacyRetirementKnown();
    if (oauthEnabled) {
      await _ensureOAuthLoaded();
      _applyOAuthState();
      await _withAccountWriteLock(_releasePendingRetirementLocked);
    }
    await _finishLegacyRetirement();
    try {
      _hasLinkedAccount = await hasLinkedAccount();
      _linkedAccountKnown = true;
    } catch (e, st) {
      _hasLinkedAccount = false;
      _log.warning('Failed to read linked account', e, st);
    }
    await _loadCachedRegisteredMachines();
    await _loadCachedMappings();
    _cacheLoaded = true;
    unawaited(_ensureMachinesFresh());
  }

  Future<void> _ensureOAuthLoaded() async {
    final session = _oauth;
    if (session == null) return;
    try {
      await session.load();
    } catch (e, st) {
      _log.warning('Failed to load the stored account session', e, st);
    }
  }

  /// Publishes the session state into the cached account flags so synchronous
  /// readers keep seeing the same authority the request paths use.
  void _applyOAuthState() {
    switch (_oauthSnapshot?.state) {
      case DecentOAuthSessionState.active:
      case DecentOAuthSessionState.renewalUnavailable:
        _authenticated = true;
        _hasLinkedAccount = true;
        _linkedAccountKnown = true;
      case DecentOAuthSessionState.reauthenticationRequired:
      case DecentOAuthSessionState.signedOut:
        _authenticated = false;
        _hasLinkedAccount = false;
        _linkedAccountKnown = true;
      case DecentOAuthSessionState.absent:
      case null:
        break;
    }
  }

  /// Completes the post-commit cleanup of a successful OAuth install.
  ///
  /// The OAuth session is already durable here, so this only removes what must
  /// no longer be usable. The retirement marker keeps a surviving legacy
  /// credential unusable even when its removal keeps failing, and the same
  /// cleanup is retried on every start until nothing survives.
  Future<void> _finishLegacyRetirement() async {
    final retirement = _legacyRetirement;
    if (retirement == _LegacyRetirement.unknown) return;
    if (retirement == _LegacyRetirement.absent &&
        _authMode != _AccountAuth.oauth) {
      return;
    }
    if (retirement == _LegacyRetirement.pending && !_oauthInstallCommitted) {
      return;
    }
    _legacyCleanupPending = !await _retireLegacyState();
  }

  /// True when the stored OAuth state proves that an install reached durable
  /// storage, so a pending guard has to become the retired marker.
  bool get _oauthInstallCommitted {
    final snapshot = _oauthSnapshot;
    if (snapshot == null) return false;
    switch (snapshot.state) {
      case DecentOAuthSessionState.absent:
        return false;
      case DecentOAuthSessionState.reauthenticationRequired:
        return snapshot.reauthenticationReason !=
            DecentOAuthReauthenticationReason.unreadable;
      case DecentOAuthSessionState.active:
      case DecentOAuthSessionState.renewalUnavailable:
      case DecentOAuthSessionState.signedOut:
        return true;
    }
  }

  Future<void> _ensureLegacyRetirementKnown() async {
    final probe = _legacyRetirementProbe ??= _probeLegacyRetirement();
    await probe;
    if (identical(_legacyRetirementProbe, probe) &&
        _legacyRetirementFailure != null) {
      _legacyRetirementProbe = null;
    }
  }

  Future<void> _probeLegacyRetirement() async {
    _pendingRetirementAcknowledged = false;
    final String? stored;
    try {
      stored = await _store.read(key: kDecentLegacyRetiredStoreKey);
    } catch (error, stackTrace) {
      _legacyRetirementFailure = error;
      _log.warning(
        'The legacy retirement marker could not be read; the stored credential '
        'stays unusable',
        error,
        stackTrace,
      );
      return;
    }
    _legacyRetirementFailure = null;
    _legacyRetirement = switch (stored) {
      null => _LegacyRetirement.absent,
      kDecentLegacyRetirementPendingRecord => _LegacyRetirement.pending,
      _ => _LegacyRetirement.retired,
    };
  }

  /// Clears a pending guard only when the stored OAuth state affirms that no
  /// session was ever installed, which restores the previous legacy link.
  /// Callers hold the account write lock.
  Future<bool> _releasePendingRetirementLocked() async {
    if (_legacyRetirement != _LegacyRetirement.pending) return false;
    if (_oauthInstallCommitted) return false;
    final snapshot = _oauthSnapshot;
    if (snapshot?.state != DecentOAuthSessionState.absent) return false;
    if (!(snapshot?.provesUncommittedInstall ?? false)) return false;
    try {
      await _store.delete(key: kDecentLegacyRetiredStoreKey);
      if (await _store.read(key: kDecentLegacyRetiredStoreKey) != null) {
        return false;
      }
    } catch (error) {
      _log.warning(
        'The pending legacy retirement guard could not be released: $error',
      );
      return false;
    }
    _legacyRetirement = _LegacyRetirement.absent;
    _pendingRetirementAcknowledged = false;
    return true;
  }

  /// Records, before the first pending guard, that no OAuth session has ever
  /// been installed here, so a later start can tell a failed install apart
  /// from a committed session that an invalidation removed. Callers hold the
  /// account write lock.
  ///
  /// False means the record is not durable, so no guard may be armed. A guard
  /// that is already pending is never given a fresh record, which would
  /// manufacture proof of a non-commitment that this process cannot observe.
  Future<bool> _prepareUninstalledBaselineLocked(
    DecentOAuthSessionProvider session,
    int attempt,
    int generation,
  ) {
    if (_legacyRetirement != _LegacyRetirement.absent) {
      return Future<bool>.value(true);
    }
    final snapshot = session.snapshot;
    if (snapshot.state != DecentOAuthSessionState.absent ||
        snapshot.provesUncommittedInstall) {
      return Future<bool>.value(true);
    }
    return session.prepareUninstalledRecord(
      stillCurrent: () =>
          attempt == _signInAttempt && generation == _authGeneration,
    );
  }

  /// Durably records the pending guard before an authoritative OAuth install.
  /// Callers hold the account write lock.
  ///
  /// True means the guard was written and read back in this process, or the
  /// stored marker already proves retirement. A guard that was only observed
  /// earlier, including one whose write was never acknowledged, is written and
  /// acknowledged again so a failed install can never restart as a successful
  /// migration.
  Future<bool> _armPendingRetirementLocked(int generation) async {
    if (generation != _authGeneration) return false;
    if (_legacyRetirement == _LegacyRetirement.unknown) return false;
    if (_legacyRetirement == _LegacyRetirement.retired) return true;
    if (_legacyRetirement == _LegacyRetirement.pending &&
        _pendingRetirementAcknowledged) {
      return true;
    }
    if (!await _writeAcknowledgedGuard(kDecentLegacyRetirementPendingRecord)) {
      _log.warning(
        'The legacy credential could not be prepared for retirement',
      );
      _pendingRetirementAcknowledged = false;
      _legacyRetirementProbe = null;
      _legacyRetirementFailure = null;
      await _ensureLegacyRetirementKnown();
      return false;
    }
    _legacyRetirement = _LegacyRetirement.pending;
    _pendingRetirementAcknowledged = true;
    return true;
  }

  /// Writes a retirement marker value and reads it back. Callers hold the
  /// account write lock.
  Future<bool> _writeAcknowledgedGuard(String value) async {
    try {
      await _store.write(key: kDecentLegacyRetiredStoreKey, value: value);
      return await _store.read(key: kDecentLegacyRetiredStoreKey) == value;
    } catch (error) {
      _log.warning('The legacy retirement marker was not acknowledged: $error');
      return false;
    }
  }

  static const List<String> _legacyStateKeys = <String>[
    'email',
    'password',
    _registeredMachinesKey,
    _identityMappingsKey,
  ];

  /// Removes every surviving legacy key and verifies the removal.
  ///
  /// The marker is written before the first deletion and retried after them,
  /// and each key is attempted and read back on its own so one failing key
  /// cannot hide another. True means the marker is durable and no legacy key
  /// survived.
  Future<bool> _retireLegacyState() {
    return _withAccountWriteLock(() async {
      if (_legacyRetirement == _LegacyRetirement.unknown) return false;
      var marker = _legacyRetirement == _LegacyRetirement.retired;
      if (!marker) marker = await _writeRetirementMarker();
      var removed = true;
      for (final key in _legacyStateKeys) {
        removed = await _deleteLegacyKey(key) && removed;
      }
      if (!marker) marker = await _writeRetirementMarker();
      return marker && removed;
    });
  }

  /// Writes the retired marker and memoizes it only after the value was read
  /// back, so a promotion that was not acknowledged never becomes the
  /// in-memory authority.
  Future<bool> _writeRetirementMarker() async {
    final acknowledged = await _writeAcknowledgedGuard('1');
    if (!acknowledged) return false;
    _legacyRetirement = _LegacyRetirement.retired;
    _pendingRetirementAcknowledged = false;
    return true;
  }

  Future<bool> _deleteLegacyKey(String key) async {
    try {
      await _store.delete(key: key);
    } catch (error) {
      _log.warning('Legacy account state could not be removed ($key): $error');
      return false;
    }
    try {
      return await _store.read(key: key) == null;
    } catch (error) {
      _log.warning(
        'Legacy account state could not be read back ($key): $error',
      );
      return false;
    }
  }

  Future<bool> _legacyCredentialPresent() async {
    try {
      return await _store.read(key: 'email') != null &&
          await _store.read(key: 'password') != null;
    } catch (_) {
      return false;
    }
  }

  Future<({String email, String password})?> _readLegacyCredentials() async {
    try {
      return await _readLegacyCredentialsStrict();
    } on _LegacyCredentialUnreadable {
      return null;
    }
  }

  /// Absence is reported only when both keys are verifiably unset.
  Future<({String email, String password})?>
  _readLegacyCredentialsStrict() async {
    final String? email;
    final String? password;
    try {
      email = await _store.read(key: 'email');
      password = await _store.read(key: 'password');
    } catch (e) {
      _log.warning('Stored account credential could not be read: $e');
      throw const _LegacyCredentialUnreadable();
    }
    if (email == null && password == null) return null;
    if (email == null || password == null) {
      throw const _LegacyCredentialUnreadable();
    }
    return (email: email, password: password);
  }

  Object _noAccountError() {
    if (oauthEnabled &&
        _oauthSnapshot?.state ==
            DecentOAuthSessionState.reauthenticationRequired) {
      return const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.reauthenticationRequired,
        'the account session requires interactive sign-in',
      );
    }
    return StateError('not logged in');
  }

  Future<void> get accountReady async {
    while (true) {
      var inFlight = _refreshFuture;
      if (inFlight == null) {
        if ((_machinesRefreshed &&
                !_machineCacheLoadFailed &&
                !_mappingCacheLoadFailed) ||
            !_cacheLoaded ||
            (!_hasLinkedAccount && _linkedAccountKnown)) {
          return;
        }
        inFlight = _ensureMachinesFresh();
      }
      await Future.any([inFlight, _refreshChanged.future]);
      final latest = _refreshFuture;
      if (latest != null && !identical(inFlight, latest)) continue;
      return;
    }
  }

  Future<void> _ensureMachinesFresh() {
    final inFlight = _refreshFuture;
    if (inFlight != null) return inFlight;
    return _trackRefresh(_backgroundRefresh());
  }

  Future<void> _trackRefresh(Future<void> future) {
    _replaceRefresh(future);
    future.whenComplete(() {
      if (identical(_refreshFuture, future)) _refreshFuture = null;
    }).ignore();
    return future;
  }

  void _replaceRefresh(Future<void>? future) {
    final changed = _refreshChanged;
    _refreshFuture = future;
    _refreshChanged = Completer<void>();
    changed.complete();
  }

  Future<void> _backgroundRefresh() async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return;
    try {
      if (_machineCacheLoadFailed) await _loadCachedRegisteredMachines();
      if (_mappingCacheLoadFailed) await _loadCachedMappings();
      if (_machinesRefreshed) return;
      final linked = await hasLinkedAccount();
      if (generation != _authGeneration) return;
      _hasLinkedAccount = linked;
      _linkedAccountKnown = true;
      if (!linked) return;
      if (!await isLoggedIn()) return;
      await refreshRegisteredMachines();
    } catch (e) {
      _log.info(
        'Background registered-machine refresh unavailable (${e.runtimeType})',
      );
    }
  }

  Future<void> _loadCachedRegisteredMachines() async {
    _machineCacheLoadFailed = false;
    try {
      final key = _cacheKey(mappings: false);
      if (key == null) return;
      final raw = await _store.read(key: key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (!await _cacheMatchesCurrentAccount(decoded, mappings: false)) return;
      final machinesJson = decoded['machines'] as List? ?? const [];
      _machines = [
        for (final m in machinesJson)
          RegisteredDecentMachine.fromJson(m as Map<String, dynamic>),
      ];
    } catch (e) {
      _machineCacheLoadFailed = true;
      _log.warning('Failed to load cached registered machines: $e');
    }
  }

  Future<void> _loadCachedMappings() async {
    _mappingCacheLoadFailed = false;
    try {
      final key = _cacheKey(mappings: true);
      if (key == null) return;
      final raw = await _store.read(key: key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (!await _cacheMatchesCurrentAccount(decoded, mappings: true)) return;
      _mappings = [
        for (final m in (decoded['mappings'] as List? ?? const []))
          _IdentityMapping.fromJson(m as Map<String, dynamic>),
      ];
    } catch (e) {
      _mappingCacheLoadFailed = true;
      _log.warning('Failed to load cached identity mappings: $e');
    }
  }

  /// The store key that belongs to the account authoritative right now.
  ///
  /// A verified OAuth session owns namespaced entries bound to its stable
  /// identifier, so state can never move between identities by email.
  String? _cacheKey({required bool mappings}) {
    switch (_authMode) {
      case _AccountAuth.oauth:
        return mappings
            ? kDecentOAuthMappingsStoreKey
            : kDecentOAuthMachinesStoreKey;
      case _AccountAuth.legacy:
        return mappings ? _identityMappingsKey : _registeredMachinesKey;
      case _AccountAuth.none:
        return null;
    }
  }

  Future<_CacheScope?> _currentCacheScope({required bool mappings}) async {
    final key = _cacheKey(mappings: mappings);
    if (key == null) return null;
    switch (_authMode) {
      case _AccountAuth.oauth:
        final accountId = _oauthSnapshot?.identity?.accountId ?? '';
        if (accountId.isEmpty) return null;
        return (key: key, account: accountId);
      case _AccountAuth.legacy:
        final email = await _store.read(key: 'email');
        if (email == null) return null;
        return (key: key, account: _normalizeEmail(email));
      case _AccountAuth.none:
        return null;
    }
  }

  Future<String?> currentAccountId() async =>
      (await _currentCacheScope(mappings: false))?.account;

  Future<bool> _cacheMatchesCurrentAccount(
    Map<String, dynamic> decoded, {
    required bool mappings,
  }) async {
    final scope = await _currentCacheScope(mappings: mappings);
    if (scope == null) return false;
    return _cacheMatchesAccount(decoded, scope.account);
  }

  bool _cacheMatchesAccount(Map<String, dynamic> decoded, String account) {
    final stored = decoded['account'];
    if (stored is! String) return false;
    if (_authMode == _AccountAuth.oauth) return stored == account;
    return _normalizeEmail(stored) == account;
  }

  Future<void> _persistRegisteredMachines(
    List<RegisteredDecentMachine> machines, {
    required _CacheScope scope,
  }) async {
    await _store.write(
      key: scope.key,
      value: jsonEncode({
        'account': scope.account,
        'machines': [for (final m in machines) m.toJson()],
      }),
    );
  }

  Future<T> _withAccountWriteLock<T>(Future<T> Function() action) {
    final run = _accountWriteLock.then((_) => action());
    _accountWriteLock = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _persistMappings(
    _CacheScope scope,
    List<_IdentityMapping> mappings,
  ) async {
    await _store.write(
      key: scope.key,
      value: jsonEncode({
        'account': scope.account,
        'mappings': [for (final m in mappings) m.toJson()],
      }),
    );
  }

  static String _normalizeEmail(String email) => email.trim().toLowerCase();

  Future<bool> login(String email, String password) async {
    if (oauthEnabled) {
      throw StateError(
        'legacy account linking is disabled; use signInWithDecent',
      );
    }
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return false;
    switch (_legacyRetirement) {
      case _LegacyRetirement.pending:
      case _LegacyRetirement.retired:
        throw StateError('the legacy account credential was retired');
      case _LegacyRetirement.unknown:
        throw StateError(
          'the stored account credential state could not be verified',
        );
      case _LegacyRetirement.absent:
        break;
    }
    final response = await _authedGet(
      email,
      password,
      '/support/api/login_test',
    );
    if (generation != _authGeneration) return false;

    final token = response.body.trim();
    if (response.statusCode == 200 && token.isNotEmpty && token != '0') {
      final storedEmail = await _store.read(key: 'email');
      if (generation != _authGeneration) return false;
      final emailChanged =
          _normalizeEmail(storedEmail ?? '') != _normalizeEmail(email);
      final committedGeneration = ++_authGeneration;
      _authenticated = false;
      _hasLinkedAccount = false;
      _linkedAccountKnown = true;
      _notifyAccountBindingChanged();
      _notifyIdentityAuthorityChanged();
      final committed = await _withAccountWriteLock(() async {
        if (committedGeneration != _authGeneration) return false;
        if (emailChanged) {
          _machines = const [];
          _mappings = const [];
          await _store.delete(key: _registeredMachinesKey);
          await _store.delete(key: _identityMappingsKey);
          _machineCacheLoadFailed = false;
          _mappingCacheLoadFailed = false;
        }
        _machinesRefreshed = false;
        await _store.write(key: 'email', value: email);
        await _store.write(key: 'password', value: token);
        return committedGeneration == _authGeneration;
      });
      if (!committed || committedGeneration != _authGeneration) return false;
      _authenticated = true;
      _hasLinkedAccount = true;
      _log.info('login -> accepted');
      await _trackRefresh(_refreshAfterLogin());
      final accepted =
          committedGeneration == _authGeneration && _authenticated == true;
      if (accepted) _notifyIdentityAuthorityChanged();
      return accepted;
    }
    _log.warning('login -> rejected');
    return false;
  }

  Future<void> _refreshAfterLogin() async {
    try {
      await refreshRegisteredMachines();
    } catch (e) {
      _log.warning('Registered-machine refresh after login failed: $e');
    }
  }

  Future<void> logout() async {
    _authGeneration++;
    _notifyAccountBindingChanged();
    _authenticated = false;
    _hasLinkedAccount = false;
    _linkedAccountKnown = true;
    _machineCacheLoadFailed = false;
    _mappingCacheLoadFailed = false;
    _replaceRefresh(null);
    _notifyIdentityAuthorityChanged();
    // A pending interactive attempt must stop before anything else happens; an
    // unsolicited callback can no longer install a session locally.
    _signInAttempt++;
    _oauthClient?.cancelPending();
    final session = _oauth;
    // The session retires its token before it awaits anything, so this call
    // invalidates local authorization synchronously and only the best-effort
    // remote revocation stays outstanding.
    final invalidation = session?.signOut();
    Object? invalidationFailure;
    if (invalidation != null && session != null) {
      unawaited(
        invalidation.catchError((Object error, StackTrace stackTrace) {
          _log.warning(
            session.isQuarantined
                ? 'Account session invalidation is quarantined; the stored '
                      'session is not claimed removed'
                : 'Account session invalidation was not durable',
            error,
            stackTrace,
          );
        }),
      );
    }
    await _withAccountWriteLock(() async {
      _machines = const [];
      _mappings = const [];
      _machinesRefreshed = false;
      for (final key in const <String>[
        _registeredMachinesKey,
        _identityMappingsKey,
        kDecentOAuthMachinesStoreKey,
        kDecentOAuthMappingsStoreKey,
        'email',
        'password',
      ]) {
        try {
          await _store.delete(key: key);
        } catch (error) {
          invalidationFailure ??= error;
        }
      }
    });
    if (invalidation != null) {
      try {
        await invalidation;
      } catch (error) {
        invalidationFailure ??= error;
      }
    }
    final failure = invalidationFailure;
    if (failure != null) throw failure;
  }

  Future<DecentWebsiteSignOut> openWebsiteSignOut() async {
    final client = _oauthClient;
    if (client == null) return DecentWebsiteSignOut.notNeeded;
    return await client.openWebsiteSignOut()
        ? DecentWebsiteSignOut.opened
        : DecentWebsiteSignOut.unavailable;
  }

  Future<String?> retainedAccountEmail() async {
    final session = _oauth;
    if (session == null) return null;
    try {
      await session.load();
    } catch (e, st) {
      _log.warning('Failed to load the stored account session', e, st);
      return null;
    }
    final snapshot = session.snapshot;
    if (snapshot.state != DecentOAuthSessionState.reauthenticationRequired) {
      return null;
    }
    return snapshot.identity?.email;
  }

  Future<bool> hasLinkedAccount() async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return false;
    final unreadable = _legacyRetirementFailure;
    if (unreadable != null) throw unreadable;
    if (oauthEnabled) _applyOAuthState();
    switch (_authMode) {
      case _AccountAuth.oauth:
        return _oauthSnapshot?.hasSession ?? false;
      case _AccountAuth.none:
        return false;
      case _AccountAuth.legacy:
        return await _store.read(key: 'email') != null &&
            await _store.read(key: 'password') != null;
    }
  }

  Future<bool> isBackendReachable({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final abort = Completer<void>();
    final timer = Timer(timeout, abort.complete);
    final request = http.AbortableRequest(
      'HEAD',
      Uri.parse(baseUrl),
      abortTrigger: abort.future,
    );
    try {
      await _httpClient
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
      return true;
    } on TimeoutException {
      if (!abort.isCompleted) abort.complete();
      return false;
    } on Exception {
      return false;
    } finally {
      timer.cancel();
    }
  }

  bool get hasLinkedCredentials =>
      !_oauthBlocksLegacy && _linkedAccountKnown && _hasLinkedAccount;

  bool get hasUsableAccountCache =>
      !_oauthBlocksLegacy &&
      _cacheLoaded &&
      _hasLinkedAccount &&
      _authenticated != false;

  List<RegisteredDecentMachine> get usableRegisteredMachines =>
      hasUsableAccountCache ? List.unmodifiable(_machines) : const [];

  Future<List<RegisteredDecentMachine>> fetchRegisteredMachines() async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) {
      throw StateError('account authentication changed');
    }
    final mode = _authMode;
    const path = '/support/api/sn?onlyespressomachines=1&withskus=1';
    final http.Response response;
    switch (mode) {
      case _AccountAuth.oauth:
        response = await _oauthSend(
          () => http.Request('GET', _accountUri(path)),
          generation: generation,
          replaySafe: true,
        );
      case _AccountAuth.legacy:
        final email = await _store.read(key: 'email');
        final password = await _store.read(key: 'password');
        if (email == null || password == null) {
          throw StateError('not logged in');
        }
        response = await _authedGet(email, password, path);
      case _AccountAuth.none:
        throw _noAccountError();
    }
    if (response.statusCode == 401 && generation == _authGeneration) {
      reportAuthenticationFailure();
    }
    if (response.statusCode != 200) {
      // An authenticated failure reports the status only: the response body of
      // an account endpoint is never quoted into a message a caller may show.
      throw Exception(
        'registered machine fetch failed (${response.statusCode})',
      );
    }
    final body = response.body.trim();
    if (body == '0') {
      throw StateError('Unexpected response: $body');
    }
    return parseRegisteredMachines(body);
  }

  Future<void> refreshRegisteredMachines() async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return;
    final scope = await _currentCacheScope(mappings: false);
    final mappingScope = await _currentCacheScope(mappings: true);
    if (generation != _authGeneration) return;
    if (scope == null || mappingScope == null) {
      throw _noAccountError();
    }
    final machines = await fetchRegisteredMachines();
    await _withAccountWriteLock(() async {
      if (generation != _authGeneration) return;
      final current = await _currentCacheScope(mappings: false);
      final currentMappingScope = await _currentCacheScope(mappings: true);
      if (current == null ||
          currentMappingScope == null ||
          current.key != scope.key ||
          current.account != scope.account ||
          currentMappingScope.key != mappingScope.key ||
          currentMappingScope.account != mappingScope.account) {
        return;
      }
      if (generation != _authGeneration) return;
      _machines = machines;
      _cacheLoaded = true;
      await _persistRegisteredMachines(machines, scope: scope);
      _machineCacheLoadFailed = false;
      await _pruneMappings(machines, mappingScope);
      _machinesRefreshed = true;
      _notifyIdentityAuthorityChanged();
    });
  }

  Future<void> saveMapping({
    required String transportType,
    required String deviceId,
    required String serial,
  }) async {
    final generation = _authGeneration;
    final accountLinked = _hasLinkedAccount;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return;
    final scope = await _currentCacheScope(mappings: true);
    if (scope == null) {
      throw StateError('not logged in');
    }
    await _withAccountWriteLock(() async {
      if (!accountLinked ||
          !hasUsableAccountCache ||
          generation != _authGeneration) {
        return;
      }
      final current = await _currentCacheScope(mappings: true);
      if (current == null ||
          current.key != scope.key ||
          current.account != scope.account) {
        return;
      }
      if (generation != _authGeneration) return;
      if (!_machines.any((machine) => machine.serial == serial)) return;
      final mappings = [
        ..._mappings.where(
          (m) => !(m.transportType == transportType && m.deviceId == deviceId),
        ),
        _IdentityMapping(
          transportType: transportType,
          deviceId: deviceId,
          serial: serial,
        ),
      ];
      await _persistMappings(scope, mappings);
      _mappings = mappings;
    });
  }

  Future<RegisteredDecentMachine?> lookupMapping({
    required String transportType,
    required String deviceId,
  }) async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return null;
    if (!hasUsableAccountCache) return null;
    if (!await hasLinkedAccount()) return null;
    if (generation != _authGeneration || !hasUsableAccountCache) return null;
    final serial = _mappings
        .where(
          (m) => m.transportType == transportType && m.deviceId == deviceId,
        )
        .map((m) => m.serial)
        .firstOrNull;
    if (serial == null) return null;
    return _machines.where((m) => m.serial == serial).firstOrNull;
  }

  Future<void> _pruneMappings(
    List<RegisteredDecentMachine> machines,
    _CacheScope scope,
  ) async {
    final serials = machines.map((m) => m.serial).toSet();
    final pruned = _mappings.where((m) => serials.contains(m.serial)).toList();
    if (pruned.length == _mappings.length) return;
    await _persistMappings(scope, pruned);
    _mappings = pruned;
  }

  Future<bool> isLoggedIn() async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return false;
    if (oauthEnabled) _applyOAuthState();
    switch (_authMode) {
      case _AccountAuth.oauth:
        return true;
      case _AccountAuth.none:
        return false;
      case _AccountAuth.legacy:
        break;
    }
    if (!await hasLinkedAccount()) return false;
    final cached = _authenticated;
    if (cached != null) return cached;
    final pending = _validationFuture;
    if (pending != null) return pending;
    final cooldownUntil = _cooldownUntil;
    if (cooldownUntil != null) {
      if (clock.now().isBefore(cooldownUntil)) return false;
      _cooldownUntil = null;
    }
    final future = verifyStoredCredentials();
    _validationFuture = future;
    future.whenComplete(() {
      _validationFuture = null;
      if (_authenticated == null) {
        _cooldownUntil = clock.now().add(retryInterval);
      }
    }).ignore();
    return future;
  }

  Future<bool> verifyStoredCredentials() async {
    await verifyStoredCredentialsStatus();
    return _authenticated ?? false;
  }

  Future<DecentAccountStatus> verifyStoredCredentialsStatus() {
    final generation = _authGeneration;
    final abort = Completer<void>();
    return _verifyStoredCredentialsStatusWithinDeadline(
      generation,
      abort,
    ).timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        abort.complete();
        return DecentAccountStatus.indeterminate;
      },
    );
  }

  Future<DecentAccountStatus> _verifyStoredCredentialsStatusWithinDeadline(
    int generation,
    Completer<void> abort,
  ) async {
    await _ensureLegacyRetirementKnown();
    if (abort.isCompleted || generation != _authGeneration) {
      return DecentAccountStatus.indeterminate;
    }
    if (oauthEnabled) _applyOAuthState();
    switch (_authMode) {
      case _AccountAuth.oauth:
        return _verifyOAuthStatus(abort);
      case _AccountAuth.legacy:
        return _verifyStoredCredentialsStatus(abort);
      case _AccountAuth.none:
        if (_legacyRetirementFailure != null) {
          return DecentAccountStatus.indeterminate;
        }
        _hasLinkedAccount = false;
        _linkedAccountKnown = true;
        _setAuthenticated(generation, false);
        return DecentAccountStatus.unauthenticated;
    }
  }

  Future<DecentAccountStatus> _verifyOAuthStatus(Completer<void> abort) async {
    final generation = _authGeneration;
    final enrolled = _oauthSnapshot?.identity?.accountId ?? '';
    if (enrolled.isEmpty) {
      return _refuseOAuthSession(generation, null);
    }
    final http.Response response;
    try {
      response = await _oauthSend(
        () => http.AbortableRequest(
          'GET',
          _accountUri('/support/api/account'),
          abortTrigger: abort.future,
        ),
        generation: generation,
        replaySafe: true,
      );
    } on DecentOAuthSessionException catch (error) {
      if (abort.isCompleted || _supersededSince(generation)) {
        return DecentAccountStatus.indeterminate;
      }
      switch (error.kind) {
        case DecentOAuthSessionErrorKind.notSignedIn:
        case DecentOAuthSessionErrorKind.reauthenticationRequired:
          if (_reconciledOAuthTerminal(generation)) {
            return DecentAccountStatus.unauthenticated;
          }
          _dropAccountCaches();
          _setAuthenticated(generation, false);
          _notifyIdentityAuthorityChanged();
          return DecentAccountStatus.unauthenticated;
        case DecentOAuthSessionErrorKind.renewalUnavailable:
        case DecentOAuthSessionErrorKind.storageFailure:
        case DecentOAuthSessionErrorKind.superseded:
          return DecentAccountStatus.indeterminate;
      }
    } on Object {
      return DecentAccountStatus.indeterminate;
    }
    if (abort.isCompleted || _supersededSince(generation)) {
      return DecentAccountStatus.indeterminate;
    }
    final status = response.statusCode;
    if (status == 401 || status == 403) {
      if (_reconciledOAuthTerminal(generation)) {
        return DecentAccountStatus.unauthenticated;
      }
      return _refuseOAuthSession(generation, enrolled);
    }
    if (status != 200) return DecentAccountStatus.indeterminate;
    final identity = parseDecentAccountIdentity(response.body);
    if (identity == null || identity.accountId != enrolled) {
      return _refuseOAuthSession(generation, enrolled);
    }
    _setAuthenticated(generation, true);
    if (!_machinesRefreshed) unawaited(_ensureMachinesFresh());
    return DecentAccountStatus.authenticated;
  }

  Future<DecentAccountStatus> _refuseOAuthSession(
    int generation,
    String? enrolled,
  ) async {
    if (generation != _authGeneration) return DecentAccountStatus.indeterminate;
    final session = _oauth;
    final current = session?.snapshot.identity?.accountId;
    if (session == null || (enrolled != null && current != enrolled)) {
      return DecentAccountStatus.indeterminate;
    }
    final invalidation = session.invalidateForReauthentication(
      expectAccountId: enrolled,
    );
    _authGeneration++;
    _notifyAccountBindingChanged();
    _dropAccountCaches();
    _replaceRefresh(null);
    _applyOAuthState();
    _setAuthenticated(_authGeneration, false);
    _notifyIdentityAuthorityChanged();
    try {
      await invalidation;
    } catch (error, stackTrace) {
      _log.warning(
        session.isQuarantined
            ? 'The refused account session is quarantined; the stored session '
                  'is not claimed removed'
            : 'The refused account session was not invalidated durably; a '
                  'restart may resume it',
        error,
        stackTrace,
      );
    }
    return DecentAccountStatus.unauthenticated;
  }

  void _dropAccountCaches() {
    _machines = const [];
    _mappings = const [];
    _machinesRefreshed = false;
    _machineCacheLoadFailed = false;
    _mappingCacheLoadFailed = false;
  }

  Future<DecentAccountStatus> _verifyStoredCredentialsStatus(
    Completer<void> abort,
  ) async {
    final generation = _authGeneration;
    if (!_legacyUsable) {
      _log.info('validation -> the legacy credential is not usable');
      _hasLinkedAccount = false;
      _linkedAccountKnown = true;
      _setAuthenticated(generation, false);
      return _accountStatus;
    }
    final email = await _store.read(key: 'email');
    final password = await _store.read(key: 'password');
    if (abort.isCompleted) return DecentAccountStatus.indeterminate;
    if (email == null || password == null) {
      _log.info('validation -> no stored credentials (account not linked)');
      if (generation == _authGeneration) {
        _hasLinkedAccount = false;
        _linkedAccountKnown = true;
      }
      _setAuthenticated(generation, false);
      return _accountStatus;
    }
    final http.Response response;
    try {
      response = await _authedGet(
        email,
        password,
        '/support/api/login_test',
        abortTrigger: abort.future,
      );
    } catch (_) {
      _log.info('validation -> indeterminate');
      return _authenticated == false
          ? DecentAccountStatus.unauthenticated
          : DecentAccountStatus.indeterminate;
    }
    if (abort.isCompleted) return DecentAccountStatus.indeterminate;
    final token = response.body.trim();
    final valid =
        response.statusCode == 200 && token.isNotEmpty && token != '0';
    final rejected =
        response.statusCode == 401 ||
        (response.statusCode == 200 && (token.isEmpty || token == '0'));
    if (!valid && !rejected) {
      _log.info('validation -> indeterminate');
      return _authenticated == false
          ? DecentAccountStatus.unauthenticated
          : DecentAccountStatus.indeterminate;
    }
    if (valid) {
      _log.info('validation -> accepted');
      _setAuthenticated(generation, valid);
      if (!_machinesRefreshed) {
        unawaited(_ensureMachinesFresh());
      }
      return _accountStatus;
    }
    _log.info('validation -> rejected');
    _setAuthenticated(generation, false);
    return _accountStatus;
  }

  DecentAccountStatus get _accountStatus => switch (_authenticated) {
    true => DecentAccountStatus.authenticated,
    false => DecentAccountStatus.unauthenticated,
    null => DecentAccountStatus.indeterminate,
  };

  void _setAuthenticated(int generation, bool value) {
    if (generation != _authGeneration) return;
    final changed = _authenticated != value;
    _authenticated = value;
    if (value) {
      _hasLinkedAccount = true;
      _linkedAccountKnown = true;
    }
    if (changed) _notifyIdentityAuthorityChanged();
  }

  void reportAuthenticationFailure() {
    _authGeneration++;
    _notifyAccountBindingChanged();
    final changed = _authenticated != false;
    _authenticated = false;
    if (changed) _notifyIdentityAuthorityChanged();
  }

  Future<bool> isAuthKnownInvalid() async {
    if (oauthEnabled) {
      switch (_oauthSnapshot?.state) {
        case DecentOAuthSessionState.active:
        case DecentOAuthSessionState.renewalUnavailable:
          return false;
        case DecentOAuthSessionState.reauthenticationRequired:
        case DecentOAuthSessionState.signedOut:
          return true;
        case DecentOAuthSessionState.absent:
        case null:
          break;
      }
    }
    return _authenticated == false;
  }

  /// Display-only address of the linked account. Never a credential.
  Future<String?> getEmail() async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) return null;
    if (oauthEnabled) _applyOAuthState();
    switch (_authMode) {
      case _AccountAuth.oauth:
        return _oauthSnapshot?.identity?.email;
      case _AccountAuth.none:
        return null;
      case _AccountAuth.legacy:
        return _store.read(key: 'email');
    }
  }

  Future<List<String>> fetchSerialNumbers() async =>
      (await fetchRegisteredMachines()).map((m) => m.serial).toList();

  Future<bool> verifyMachineSerial(String serial) async {
    final list = await fetchSerialNumbers();
    return list.contains(serial);
  }

  Future<http.Response> uploadAppLogs(
    String body, {
    required bool Function() isAllowed,
    required Duration timeout,
  }) async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) {
      throw StateError('account authentication changed');
    }
    if (await isAuthKnownInvalid()) {
      throw StateError('account authentication rejected');
    }
    switch (_authMode) {
      case _AccountAuth.oauth:
        // Never replayed: an app log upload is not a read. The caller's deadline
        // covers the renewal wait as well as the transport, and cancels both.
        final abort = Completer<void>();
        void stop() {
          if (!abort.isCompleted) abort.complete();
        }

        final timer = Timer(timeout, stop);
        try {
          return await _oauthSend(
            () =>
                http.AbortableRequest(
                    'POST',
                    _accountUri('/support/api/applog_upload'),
                    abortTrigger: abort.future,
                  )
                  ..headers['content-type'] = 'application/json; charset=utf-8'
                  ..bodyBytes = utf8.encode(body),
            generation: generation,
            allowed: isAllowed,
          ).timeout(
            timeout,
            onTimeout: () {
              stop();
              throw TimeoutException('app log upload did not complete in time');
            },
          );
        } finally {
          timer.cancel();
        }
      case _AccountAuth.none:
        throw _noAccountError();
      case _AccountAuth.legacy:
        break;
    }
    final email = await _store.read(key: 'email');
    final password = await _store.read(key: 'password');
    if (email == null || password == null) {
      throw StateError('not logged in');
    }
    if (generation != _authGeneration || !isAllowed()) {
      throw StateError('upload cancelled');
    }
    final basic = base64Encode(
      utf8.encode('${email.trim()}:${password.trim()}'),
    );
    final abort = Completer<void>();
    final timer = Timer(timeout, abort.complete);
    final request =
        http.AbortableRequest(
            'POST',
            Uri.parse('$baseUrl/support/api/applog_upload'),
            abortTrigger: abort.future,
          )
          ..followRedirects = false
          ..headers.addAll({
            'authorization': 'Basic $basic',
            'content-type': 'application/json; charset=utf-8',
          })
          ..bodyBytes = utf8.encode(body);
    final http.Response response;
    try {
      response = await http.Response.fromStream(
        await _httpClient.send(request),
      );
    } finally {
      timer.cancel();
    }
    if (response.statusCode == 401 && generation == _authGeneration) {
      reportAuthenticationFailure();
    }
    return response;
  }

  Future<SupportMessageReceipt> sendSupportMessage({
    required String subject,
    required String body,
    Future<void>? abortTrigger,
  }) async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) {
      throw StateError('account authentication changed');
    }
    if (await isAuthKnownInvalid()) {
      throw StateError('account authentication rejected');
    }
    switch (_authMode) {
      case _AccountAuth.oauth:
        // Never replayed: a retry would file a second support message.
        final uri = _accountUri(
          '/support/api/email?${Uri(queryParameters: {'subject': subject, 'body': body}).query}',
        );
        final trigger = abortTrigger;
        var aborted = false;
        if (trigger != null) {
          unawaited(trigger.then((_) => aborted = true));
        }
        final response = await _oauthSend(
          () => trigger == null
              ? http.Request('GET', uri)
              : http.AbortableRequest('GET', uri, abortTrigger: trigger),
          generation: generation,
          allowed: trigger == null ? null : () => !aborted,
        );
        if (response.statusCode == 401 && generation == _authGeneration) {
          reportAuthenticationFailure();
        }
        return _supportMessageReceipt(response);
      case _AccountAuth.none:
        throw _noAccountError();
      case _AccountAuth.legacy:
        break;
    }
    final email = await _store.read(key: 'email');
    final password = await _store.read(key: 'password');
    if (email == null || password == null) {
      throw StateError('not logged in');
    }
    if (generation != _authGeneration) {
      throw StateError('account authentication changed');
    }
    final query = Uri(queryParameters: {'subject': subject, 'body': body})
        .query;
    final response = await _authedGet(
      email,
      password,
      '/support/api/email?$query',
      abortTrigger: abortTrigger,
    );
    if (response.statusCode == 401 && generation == _authGeneration) {
      reportAuthenticationFailure();
    }
    return _supportMessageReceipt(response);
  }

  SupportMessageReceipt _supportMessageReceipt(http.Response response) {
    if (response.statusCode != 200) {
      throw Exception('support message failed (${response.statusCode})');
    }
    final responseBody = response.body.trim();
    if (responseBody.isEmpty || responseBody == '0') {
      throw Exception('support message rejected');
    }
    if (responseBody == '1') return const SupportMessageReceipt();
    try {
      final json = jsonDecode(responseBody) as Map<String, dynamic>;
      final messageId = _parseSupportMessageId(json['messageId']);
      return SupportMessageReceipt(messageId: messageId);
    } catch (_) {
      return const SupportMessageReceipt();
    }
  }

  static String _parseSupportMessageId(Object? value) {
    if (value is! String && value is! int) throw const FormatException();
    final id = value.toString();
    if (id.isEmpty ||
        id.startsWith('0') ||
        id == '1' ||
        id.length > _maxSupportIdLength ||
        RegExp(r'[^0-9]').hasMatch(id)) {
      throw const FormatException();
    }
    return id;
  }

  Future<void> emailSerialMismatch(String serial) async {
    await sendSupportMessage(
      subject:
          'My machine serial number #$serial is not associated with my login',
      body:
          'I linked my Decaid app to my Decent account, and found that this '
          'account does not list the machine #$serial I am currently connected to.',
    );
  }

  /// Cancels a pending interactive sign-in, if one is running.
  ///
  /// The attempt is fenced as well, so a cancel still takes effect when the
  /// browser callback already arrived and the result is being prepared.
  void cancelDecentSignIn() {
    _signInAttempt++;
    _oauthClient?.cancelPending();
  }

  /// True when a linked legacy account can still be moved to OAuth.
  ///
  /// A caller can offer the migration without ever reading the credential.
  Future<bool> legacyAccountMigratable() async {
    if (!oauthEnabled) return false;
    await _ensureOAuthLoaded();
    await _ensureLegacyRetirementKnown();
    _applyOAuthState();
    if (_authMode != _AccountAuth.legacy) return false;
    return _legacyCredentialPresent();
  }

  /// Whether a form may still offer the legacy email/password sign-in.
  Future<DecentLegacySignInAvailability> legacySignInAvailability() async {
    await _ensureLegacyRetirementKnown();
    return switch (_legacyRetirement) {
      _LegacyRetirement.absent => DecentLegacySignInAvailability.available,
      _LegacyRetirement.pending => DecentLegacySignInAvailability.retired,
      _LegacyRetirement.retired => DecentLegacySignInAvailability.retired,
      _LegacyRetirement.unknown => DecentLegacySignInAvailability.unverified,
    };
  }

  /// Runs one explicit interactive sign-in and, on success, installs the
  /// verified session before retiring the legacy credential.
  ///
  /// A cancelled attempt, an unverifiable legacy identity and a different
  /// account all leave the existing link and its caches exactly as they were.
  Future<DecentSignInOutcome> signInWithDecent({
    bool switchAccount = false,
  }) async {
    final client = _oauthClient;
    final session = _oauth;
    if (client == null || session == null) {
      throw StateError('Decent sign-in is not enabled');
    }
    // Fenced before the first await: a cancel or sign-out that lands while the
    // stored session is still loading must still stop this attempt.
    final attempt = ++_signInAttempt;
    await _ensureOAuthLoaded();
    await _ensureLegacyRetirementKnown();
    if (attempt != _signInAttempt) return DecentSignInOutcome.cancelled;
    final generation = ++_authGeneration;
    _replaceRefresh(null);

    final DecentOAuthSession authorized;
    try {
      authorized = await client.authorize(
        freshAuthentication:
            _oauthSnapshot?.state == DecentOAuthSessionState.signedOut,
      );
    } on DecentOAuthException catch (error) {
      if (error.kind == DecentOAuthErrorKind.cancelled) {
        return DecentSignInOutcome.cancelled;
      }
      rethrow;
    }
    if (attempt != _signInAttempt) return DecentSignInOutcome.cancelled;
    _requireGeneration(generation);

    final candidateId = authorized.identity.accountId;
    ({String email, String password})? credentials;
    if (_legacyProofAllowed) {
      try {
        credentials = await _readLegacyCredentialsStrict();
      } on _LegacyCredentialUnreadable {
        return DecentSignInOutcome.identityUnverifiable;
      }
      if (attempt != _signInAttempt) return DecentSignInOutcome.cancelled;
      _requireGeneration(generation);
    }
    DecentAccountIdentity? legacyIdentity;
    if (credentials != null) {
      try {
        legacyIdentity = await client.fetchIdentityWithLegacyCredential(
          email: credentials.email,
          password: credentials.password,
        );
      } on DecentOAuthException {
        return DecentSignInOutcome.identityUnverifiable;
      }
      if (attempt != _signInAttempt) return DecentSignInOutcome.cancelled;
      _requireGeneration(generation);
    }

    final oauthIdentity = session.snapshot.identity?.accountId;
    final boundId = oauthIdentity ?? legacyIdentity?.accountId ?? '';
    final sameAccount = boundId.isEmpty || boundId == candidateId;
    if (!sameAccount && !switchAccount) {
      return DecentSignInOutcome.differentAccount;
    }

    // Account-bound legacy state may only follow a genuine migration: a legacy
    // credential verified as exactly this account, and no OAuth identity that
    // already owns its own caches. A different account drops the previous
    // identity's state before anything is staged.
    final migratingLegacy =
        oauthIdentity == null &&
        credentials != null &&
        legacyIdentity?.accountId == candidateId;
    if (migratingLegacy) {
      final staged = await _stageAccountCaches(
        candidateId,
        attempt: attempt,
        generation: generation,
      );
      if (!staged) return DecentSignInOutcome.cancelled;
    } else if (!sameAccount) {
      final discarded = await _discardOAuthCachesForSwitch(
        attempt: attempt,
        generation: generation,
      );
      if (!discarded) return DecentSignInOutcome.cancelled;
    }
    // The durable install is the commit point; nothing staged may be published
    // once the attempt was cancelled or the account authority changed.
    if (attempt != _signInAttempt) return DecentSignInOutcome.cancelled;
    _requireGeneration(generation);
    try {
      await _commitOAuthInstall(
        session,
        authorized,
        attempt: attempt,
        generation: generation,
        protectLegacy: credentials != null,
      );
    } on Object catch (error) {
      final cancelled =
          attempt != _signInAttempt &&
          error is DecentOAuthSessionException &&
          error.kind == DecentOAuthSessionErrorKind.superseded;
      await _discardStaging(attempt);
      if (cancelled) return DecentSignInOutcome.cancelled;
      rethrow;
    }

    final cleanupComplete = await _retireLegacyState();
    final current = attempt == _signInAttempt && generation == _authGeneration;
    if (current) {
      _notifyAccountBindingChanged();
      _legacyCleanupPending = !cleanupComplete;
      _applyOAuthState();
      _machinesRefreshed = false;
      _cacheLoaded = false;
      _notifyIdentityAuthorityChanged();
      await _withAccountWriteLock(() async {
        _claimStagingLocked(attempt);
        await _loadCachedRegisteredMachines();
        await _loadCachedMappings();
        _cacheLoaded = true;
      });
      unawaited(_ensureMachinesFresh());
    } else {
      await _discardStaging(attempt);
    }
    if (attempt != _signInAttempt) return DecentSignInOutcome.cancelled;

    if (!cleanupComplete) {
      return DecentSignInOutcome.signedInWithPendingLegacyCleanup;
    }
    return migratingLegacy
        ? DecentSignInOutcome.migratedLegacyAccount
        : DecentSignInOutcome.signedIn;
  }

  void _requireGeneration(int generation) {
    if (generation != _authGeneration) {
      throw StateError('the account changed during sign-in');
    }
  }

  Future<void> _commitOAuthInstall(
    DecentOAuthSessionProvider session,
    DecentOAuthSession authorized, {
    required int attempt,
    required int generation,
    required bool protectLegacy,
  }) {
    return _withAccountWriteLock(() async {
      _requireGeneration(generation);
      if (attempt != _signInAttempt) throw _supersededInstall();
      if (protectLegacy) {
        final prepared = await _prepareUninstalledBaselineLocked(
          session,
          attempt,
          generation,
        );
        _requireGeneration(generation);
        if (attempt != _signInAttempt) throw _supersededInstall();
        if (!prepared) {
          throw const DecentOAuthSessionException(
            DecentOAuthSessionErrorKind.storageFailure,
            'the legacy credential could not be protected before the install',
          );
        }
      }
      if (!await _armPendingRetirementLocked(generation)) {
        _requireGeneration(generation);
        throw const DecentOAuthSessionException(
          DecentOAuthSessionErrorKind.storageFailure,
          'the legacy credential retirement could not be prepared',
        );
      }
      try {
        if (attempt != _signInAttempt || generation != _authGeneration) {
          throw _supersededInstall();
        }
        await session.install(
          authorized,
          stillCurrent: () =>
              attempt == _signInAttempt && generation == _authGeneration,
        );
      } on Object {
        await _releasePendingRetirementLocked();
        rethrow;
      }
    });
  }

  DecentOAuthSessionException _supersededInstall() =>
      const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.superseded,
        'the sign-in attempt was superseded before the session was installed',
      );

  /// Copies the account-bound legacy caches into the OAuth namespace, bound to
  /// the verified identifier, before the durable OAuth install. Until that
  /// install happens the staged entries are inert and the legacy credential
  /// stays authoritative.
  ///
  /// The copy is fenced by the attempt and the authentication generation, and
  /// a superseded attempt withdraws only the entries it wrote itself.
  Future<bool> _stageAccountCaches(
    String accountId, {
    required int attempt,
    required int generation,
  }) {
    return _withAccountWriteLock(() async {
      if (!_attemptCurrent(attempt, generation)) return false;
      await _stageCache(
        from: _registeredMachinesKey,
        to: kDecentOAuthMachinesStoreKey,
        field: 'machines',
        accountId: accountId,
        attempt: attempt,
      );
      if (!_attemptCurrent(attempt, generation)) {
        await _discardStagingLocked(attempt);
        return false;
      }
      await _stageCache(
        from: _identityMappingsKey,
        to: kDecentOAuthMappingsStoreKey,
        field: 'mappings',
        accountId: accountId,
        attempt: attempt,
      );
      if (!_attemptCurrent(attempt, generation)) {
        await _discardStagingLocked(attempt);
        return false;
      }
      return true;
    });
  }

  /// Drops the previous identity's caches before an explicit account switch.
  /// Callers hold no lock.
  Future<bool> _discardOAuthCachesForSwitch({
    required int attempt,
    required int generation,
  }) {
    return _withAccountWriteLock(() async {
      if (!_attemptCurrent(attempt, generation)) return false;
      _machines = const [];
      _mappings = const [];
      await _discardOAuthCaches();
      return true;
    });
  }

  bool _attemptCurrent(int attempt, int generation) =>
      attempt == _signInAttempt && generation == _authGeneration;

  /// Withdraws staged entries that this attempt wrote and nobody replaced.
  Future<void> _discardStaging(int attempt) =>
      _withAccountWriteLock(() => _discardStagingLocked(attempt));

  /// Withdraws staged entries owned by [attempt]. Callers hold the account
  /// write lock, so no newer attempt can have staged since the last check.
  Future<void> _discardStagingLocked(int attempt) async {
    if (_cacheStagedBy != attempt) return;
    _cacheStagedBy = null;
    await _discardOAuthCaches();
  }

  /// Keeps the entries [attempt] staged, now that the durable install made
  /// them the authority of the new session.
  void _claimStagingLocked(int attempt) {
    if (_cacheStagedBy == attempt) _cacheStagedBy = null;
  }

  Future<void> _stageCache({
    required String from,
    required String to,
    required String field,
    required String accountId,
    required int attempt,
  }) async {
    try {
      final raw = await _store.read(key: from);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final stored = decoded['account'];
      final currentEmail = await _store.read(key: 'email');
      if (stored is! String || currentEmail == null) return;
      if (_normalizeEmail(stored) != _normalizeEmail(currentEmail)) return;
      await _store.write(
        key: to,
        value: jsonEncode(<String, Object?>{
          'account': accountId,
          field: decoded[field],
        }),
      );
      _cacheStagedBy = attempt;
    } catch (e) {
      _log.warning('Cached account state was not staged for migration: $e');
    }
  }

  Future<void> _discardOAuthCaches() async {
    for (final key in const <String>[
      kDecentOAuthMachinesStoreKey,
      kDecentOAuthMappingsStoreKey,
    ]) {
      try {
        await _store.delete(key: key);
      } catch (e) {
        _log.warning('Staged account state could not be discarded: $e');
      }
    }
  }

  /// Account paths for which an automatic retry cannot change the outcome.
  static const Set<String> _replayableAccountPaths = <String>{
    '/support/api/account',
    '/support/api/sn',
    '/support/api/login_test',
  };

  /// Narrow seam for an account-scoped request whose caller owns the transport.
  ///
  /// The caller keeps its own permission, consent and path validation; this
  /// adds the account credential, rechecks the caller's permission immediately
  /// before dispatch and refuses to replay anything but the allowlisted reads.
  /// [build] may be called more than once and must not carry state between
  /// calls.
  Future<http.Response> sendAccountRequest(
    http.BaseRequest Function() build, {
    bool replaySafe = false,
    bool Function()? stillAllowed,
    void Function()? beforeDispatch,
  }) async {
    final generation = _authGeneration;
    await _ensureLegacyRetirementKnown();
    if (generation != _authGeneration) {
      throw StateError('account request cancelled');
    }
    final mode = _authMode;
    if (mode == _AccountAuth.none) throw _noAccountError();
    bool allowed() =>
        generation == _authGeneration && (stillAllowed?.call() ?? true);
    _requireReplayPolicy(replaySafe, build());
    if (!allowed()) {
      throw StateError('account request cancelled');
    }
    if (mode == _AccountAuth.oauth) {
      return _oauthSend(
        build,
        generation: generation,
        replaySafe: replaySafe,
        allowed: stillAllowed,
        beforeDispatch: beforeDispatch,
      );
    }
    if (await isAuthKnownInvalid()) {
      throw StateError('account authentication rejected');
    }
    final credentials = await _readLegacyCredentials();
    if (credentials == null) throw StateError('not logged in');
    final basic = base64Encode(
      utf8.encode('${credentials.email.trim()}:${credentials.password.trim()}'),
    );
    final request = build()
      ..followRedirects = false
      ..headers['authorization'] = 'Basic $basic';
    if (!_isApprovedAccountOrigin(request.url)) {
      throw ArgumentError.value(
        request.url.toString(),
        'request',
        'only the approved account origin may carry the credential',
      );
    }
    if (!allowed()) {
      throw StateError('account request cancelled');
    }
    beforeDispatch?.call();
    final response = await http.Response.fromStream(
      await _httpClient.send(request),
    );
    if (response.statusCode != 401 || generation != _authGeneration) {
      return response;
    }
    final current = await _readLegacyCredentials();
    if (generation != _authGeneration ||
        current == null ||
        current.email != credentials.email ||
        current.password != credentials.password) {
      return response;
    }
    reportAuthenticationFailure();
    return response;
  }

  void _requireReplayPolicy(bool replaySafe, http.BaseRequest request) {
    if (!replaySafe) return;
    final url = request.url;
    if (request.method != 'GET' ||
        !_replayableAccountPaths.contains(url.path) ||
        !_isApprovedAccountOrigin(url)) {
      throw ArgumentError.value(
        url.toString(),
        'replaySafe',
        'only allowlisted account reads may be retried automatically',
      );
    }
  }

  bool _isApprovedAccountOrigin(Uri uri) {
    final base = Uri.parse(baseUrl);
    return uri.scheme == base.scheme &&
        uri.hasAuthority &&
        uri.userInfo.isEmpty &&
        uri.host.toLowerCase() == base.host.toLowerCase() &&
        uri.port == base.port;
  }

  Uri _accountUri(String path) => Uri.parse('$baseUrl$path');

  Future<http.Response> _oauthSend(
    http.BaseRequest Function() build, {
    required int generation,
    bool replaySafe = false,
    bool Function()? allowed,
    void Function()? beforeDispatch,
  }) async {
    final session = _oauth;
    if (session == null) throw StateError('not logged in');
    bool stillAllowed() =>
        generation == _authGeneration && (allowed?.call() ?? true);
    if (!stillAllowed()) {
      throw StateError('account authentication changed');
    }
    try {
      final response = await session.send(
        build,
        replaySafe: replaySafe,
        stillAllowed: stillAllowed,
        onDispatch: beforeDispatch,
      );
      _reconcileOAuthTerminal(generation);
      return response;
    } on Object {
      _reconcileOAuthTerminal(generation);
      rethrow;
    }
  }

  /// Withdraws the cached authority of a session the provider has just ended,
  /// whether the request answered or threw.
  ///
  /// Fenced by the caller's generation, so a superseded attempt never clears a
  /// successor session, and by the published flags, so one terminal transition
  /// produces exactly one invalidation and one notification. A renewal that is
  /// merely unavailable reconciles nothing.
  void _reconcileOAuthTerminal(int generation) {
    if (!_oauthBlocksLegacy || generation != _authGeneration) return;
    if (!_hasLinkedAccount && _authenticated == false && _linkedAccountKnown) {
      return;
    }
    _oauthTerminalGeneration = generation;
    _authGeneration++;
    _notifyAccountBindingChanged();
    _dropAccountCaches();
    _replaceRefresh(null);
    _hasLinkedAccount = false;
    _linkedAccountKnown = true;
    _applyOAuthState();
    _notifyIdentityAuthorityChanged();
  }

  /// True when this caller's own terminal outcome is the reason its generation
  /// is no longer current, so its verification keeps reporting that outcome.
  bool _reconciledOAuthTerminal(int generation) =>
      _oauthTerminalGeneration == generation &&
      _authGeneration == generation + 1;

  bool _supersededSince(int generation) =>
      generation != _authGeneration && !_reconciledOAuthTerminal(generation);

  Future<http.Response> _authedGet(
    String email,
    String password,
    String path, {
    Future<void>? abortTrigger,
  }) async {
    final basic = base64Encode(
      utf8.encode("${email.trim()}:${password.trim()}"),
    );
    final uri = Uri.parse('$baseUrl$path');
    final request = abortTrigger == null
        ? http.Request('GET', uri)
        : http.AbortableRequest('GET', uri, abortTrigger: abortTrigger);
    request
      ..followRedirects = false
      ..headers['authorization'] = "Basic $basic";
    return http.Response.fromStream(await _httpClient.send(request));
  }
}
