import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;

import 'credential_store.dart';
import 'decent_oauth_client.dart';

/// Single versioned envelope holding the whole account session.
const String kDecentOAuthSessionStoreKey = 'decent_oauth_session';

/// Versioned record of an install that has not been confirmed as committed.
const String kDecentOAuthSessionStagedStoreKey = 'decent_oauth_session_staged';

const String kDecentOAuthSignedOutStoreRecord = 'v1:signedOut';

const int _envelopeVersion = 1;

enum DecentOAuthSessionState {
  /// Nothing has ever been stored; the anonymous default.
  absent,

  /// A verified session is stored and can be used.
  active,

  /// A session is stored but renewal cannot be attempted right now.
  renewalUnavailable,

  /// Interactive sign-in is required; no stored credential is usable.
  reauthenticationRequired,

  /// The user signed out locally; never fall back to another credential.
  signedOut,
}

enum DecentOAuthReauthenticationReason { interrupted, rejected, unreadable }

enum DecentOAuthSessionErrorKind {
  notSignedIn,
  reauthenticationRequired,
  renewalUnavailable,
  storageFailure,
  superseded,
}

class DecentOAuthSessionException implements Exception {
  const DecentOAuthSessionException(this.kind, this.message);

  final DecentOAuthSessionErrorKind kind;
  final String message;

  @override
  String toString() => 'DecentOAuthSessionException(${kind.name}): $message';
}

class DecentOAuthSessionSnapshot {
  const DecentOAuthSessionSnapshot({
    required this.state,
    required this.revision,
    this.identity,
    this.reauthenticationReason,
    this.provesUncommittedInstall = false,
  });

  final DecentOAuthSessionState state;

  /// Monotonic stamp that changes whenever the stored token pair changes.
  final int revision;

  final DecentAccountIdentity? identity;

  final DecentOAuthReauthenticationReason? reauthenticationReason;

  /// The stored envelope affirms that no OAuth session has ever been installed
  /// here, so a missing session cannot be one that was removed.
  final bool provesUncommittedInstall;

  /// A stored session exists, possibly awaiting renewal. Never implies the
  /// tokens can be used right now.
  bool get hasSession =>
      state == DecentOAuthSessionState.active ||
      state == DecentOAuthSessionState.renewalUnavailable;
}

/// Owns the single OAuth account session of this process.
///
/// Persists one versioned envelope, serializes renewal across consumers, and
/// never hands out tokens; [send] is the only way a consumer uses a session.
class DecentOAuthSessionProvider {
  DecentOAuthSessionProvider({
    required this._client,
    required CredentialStore credentialStore,
    CredentialStore? quarantine,
    this._originReachable,
    this.refreshLeeway = const Duration(minutes: 1),
    this.unreachableCooldown = const Duration(seconds: 30),
  }) : _store = credentialStore,
       _quarantineStore = quarantine;

  final DecentOAuthClient _client;
  final CredentialStore _store;

  /// The independent legacy store that guards the stored session, so a start
  /// can refuse authority while the session store itself refuses every write
  /// and delete.
  final CredentialStore? _quarantineStore;
  final Future<bool> Function()? _originReachable;

  /// Renew this long before the access token expires.
  final Duration refreshLeeway;

  /// Upper bound on how often an unreachable origin is probed again.
  final Duration unreachableCooldown;

  final StreamController<DecentOAuthSessionSnapshot> _changes =
      StreamController<DecentOAuthSessionSnapshot>.broadcast();

  OAuthTokenPair? _pair;
  DecentAccountIdentity? _identity;
  DecentOAuthReauthenticationReason? _reauthReason;
  bool _signedOut = false;
  int _revision = 0;
  int _rejectedRevision = -1;
  int _generation = 0;
  int? _rotatedRevision;
  bool _rotatedAfterRejection = false;
  bool _provesUncommittedInstall = false;
  _SessionMarker _marker = _SessionMarker.absent;
  bool _loaded = false;
  Future<DecentOAuthSessionSnapshot>? _inFlightLoad;
  DateTime? _unreachableUntil;
  Future<void>? _renewal;
  Future<void> _writeLock = Future<void>.value();

  DecentOAuthSessionSnapshot get snapshot => DecentOAuthSessionSnapshot(
    state: _state,
    revision: _revision,
    identity: _identity,
    reauthenticationReason: _reauthReason,
    provesUncommittedInstall: _provesUncommittedInstall,
  );

  Stream<DecentOAuthSessionSnapshot> get changes => _changes.stream;

  /// True when a token-free marker in the independent store records that the
  /// stored session could neither be invalidated nor removed. A quarantined
  /// provider publishes no session authority, and its restart is expected to
  /// refuse the stored envelope as well.
  bool get isQuarantined =>
      _marker == _SessionMarker.quarantine || _marker == _SessionMarker.unknown;

  DecentOAuthSessionState get _state {
    if (_reauthReason != null) {
      return DecentOAuthSessionState.reauthenticationRequired;
    }
    final pair = _pair;
    if (pair != null) {
      return _needsRenewal(pair) && _isCoolingDown
          ? DecentOAuthSessionState.renewalUnavailable
          : DecentOAuthSessionState.active;
    }
    return _signedOut
        ? DecentOAuthSessionState.signedOut
        : DecentOAuthSessionState.absent;
  }

  bool _needsRenewal(OAuthTokenPair pair) =>
      pair.isExpiredAt(clock.now().add(refreshLeeway)) ||
      _rejectedRevision >= _revision;

  bool get _isCoolingDown {
    final until = _unreachableUntil;
    return until != null && clock.now().isBefore(until);
  }

  void dispose() {
    if (!_changes.isClosed) {
      _changes.close();
    }
  }

  /// Reads the persisted envelope once. Malformed, unknown or unreadable state
  /// fails closed into interactive reauthentication and never yields a session.
  ///
  /// Repeated calls are answered from the published snapshot, so a caller
  /// cannot reapply a marker that an in-flight renewal wrote before it was
  /// allowed to rotate the stored pair.
  Future<DecentOAuthSessionSnapshot> load() {
    if (_loaded) return Future<DecentOAuthSessionSnapshot>.value(snapshot);
    final inFlight = _inFlightLoad;
    if (inFlight != null) return inFlight;
    final future = _readStoredOnce();
    _inFlightLoad = future;
    future.whenComplete(() {
      if (identical(_inFlightLoad, future)) _inFlightLoad = null;
    }).ignore();
    return future;
  }

  Future<DecentOAuthSessionSnapshot> _readStoredOnce() {
    final generation = _generation;
    return _withWriteLock(() async {
      final marker = await _observeMarkerLocked();
      if (marker != _SessionMarker.absent) {
        if (generation == _generation) {
          if (marker == _SessionMarker.signedOut) {
            await _discardStagedInstall();
            _publishSignedOut();
            _loaded = true;
          } else {
            _requireReauthentication(
              DecentOAuthReauthenticationReason.unreadable,
              persist: false,
            );
          }
        }
        return snapshot;
      }
      final String? stored;
      try {
        stored = await _recoverStagedInstall();
      } on Object {
        if (generation == _generation) {
          _requireReauthentication(
            DecentOAuthReauthenticationReason.unreadable,
          );
        }
        return snapshot;
      }
      if (generation == _generation) {
        _applyStored(stored);
        _loaded = true;
      }
      return snapshot;
    });
  }

  /// Affirms durably that no OAuth session has been installed here, so a
  /// missing envelope on a later start is never read as a removed session.
  ///
  /// True means the record is durable, or an existing record already proves it.
  Future<bool> prepareUninstalledRecord({bool Function()? stillCurrent}) async {
    await load();
    final generation = _generation;
    bool withdrawn() => stillCurrent != null && !stillCurrent();
    return _withWriteLock(() async {
      if (generation != _generation || withdrawn() || !_loaded) return false;
      if (_provesUncommittedInstall) return true;
      if (_pair != null || _reauthReason != null || _signedOut) return false;
      final String? stored;
      try {
        stored = await _store.read(key: kDecentOAuthSessionStoreKey);
      } on Object {
        return false;
      }
      if (stored != null) return false;
      try {
        await _persist(_uninstalledEnvelope());
      } on DecentOAuthSessionException {
        return false;
      }
      if (generation != _generation || withdrawn()) return false;
      _provesUncommittedInstall = true;
      _emit();
      return true;
    });
  }

  /// Stores a verified session and only then makes it current.
  ///
  /// Fenced against concurrent [load], [install] and [signOut]: a later call
  /// wins and an older one never publishes or overwrites its durable state.
  Future<DecentOAuthSessionSnapshot> install(
    DecentOAuthSession session, {
    bool Function()? stillCurrent,
  }) {
    _checkSession(session);
    final generation = ++_generation;
    final identity = session.identity;
    final tokens = session.tokens;
    bool withdrawn() => stillCurrent != null && !stillCurrent();
    return _withWriteLock(() async {
      _requireCurrent(generation);
      if (withdrawn()) throw _superseded();
      _withdrawUninstalledProof();
      // The marker is observed before the first mutation. While it is present,
      // unknown or unreadable the stored envelope carries no authority, so its
      // rejected blob is never this install's rollback target.
      final guarded = await _observeMarkerLocked() != _SessionMarker.absent;
      _requireCurrent(generation);
      if (withdrawn()) throw _superseded();
      final previous = guarded ? null : await _recoverStagedInstall();
      final candidate = _activeEnvelope(identity, tokens);
      try {
        await _stageInstall(previous, candidate);
        _requireCurrent(generation);
        if (withdrawn()) throw _superseded();
        await _commitInstall(candidate);
        _requireCurrent(generation);
        if (withdrawn()) throw _superseded();
        // Lifting the marker is part of the install: the durable candidate is
        // the commit point, and one whose marker cannot be proven absent stays
        // unconfirmed, so its removal stays inside this rollback scope.
        if (guarded) {
          final released = await _releaseQuarantineLocked(generation);
          _requireCurrent(generation);
          if (withdrawn()) throw _superseded();
          if (!released) {
            throw const DecentOAuthSessionException(
              DecentOAuthSessionErrorKind.storageFailure,
              'the account session quarantine could not be lifted',
            );
          }
        }
        _requireCurrent(generation);
        if (withdrawn()) throw _superseded();
      } on Object {
        await _discardInstall(previous, generation);
        rethrow;
      }
      _pair = tokens;
      _identity = identity;
      _reauthReason = null;
      _signedOut = false;
      _revision++;
      _rejectedRevision = -1;
      _rotatedRevision = null;
      _rotatedAfterRejection = false;
      _unreachableUntil = null;
      _provesUncommittedInstall = false;
      _loaded = true;
      _emit();
      return snapshot;
    });
  }

  /// Invalidates the session locally at once, then persists a tombstone so a
  /// surviving legacy credential cannot take over after a restart. Server
  /// revocation is best effort and never renews a token to perform it.
  Future<void> signOut({bool revokeRemotely = true}) async {
    final generation = ++_generation;
    final accessToken = _pair?.accessToken;
    _pair = null;
    _identity = null;
    _reauthReason = null;
    _signedOut = true;
    _rejectedRevision = -1;
    _rotatedRevision = null;
    _rotatedAfterRejection = false;
    _unreachableUntil = null;
    _provesUncommittedInstall = false;
    _loaded = true;
    _emit();
    await _withWriteLock(() async {
      final tombstone = _envelope(<String, Object?>{
        'state': DecentOAuthSessionState.signedOut.name,
      });
      var durable = true;
      var tombstoneStored = true;
      try {
        await _persist(tombstone);
      } on DecentOAuthSessionException {
        // A tombstone that cannot be written must still leave no usable
        // session; when the envelope cannot be removed either, the independent
        // quarantine marker is what keeps a later start from applying it.
        tombstoneStored = false;
        durable = await _tryRemoveStoredEnvelope();
      }
      await _discardStagedInstall();
      if (!durable) {
        if (generation != _generation) return;
        await _quarantineOrFail(
          generation,
          'the signed-out account session could not be removed',
        );
      }
      if (!await _recordSignedOutLocked(
        generation,
        tombstoneStored: tombstoneStored,
      )) {
        throw const DecentOAuthSessionException(
          DecentOAuthSessionErrorKind.storageFailure,
          'the account session was invalidated, but the requirement that the '
          'next sign-in authenticates again could not be recorded',
        );
      }
    });
    if (!revokeRemotely || accessToken == null) return;
    if (generation != _generation) return;
    try {
      await _client.revoke(accessToken);
    } on DecentOAuthException {
      // Revocation is best effort; the local authorization is already gone.
    }
  }

  Future<void> invalidateForReauthentication({
    DecentOAuthReauthenticationReason reason =
        DecentOAuthReauthenticationReason.rejected,
    String? expectAccountId,
  }) async {
    final identity = _identity;
    if (expectAccountId != null && identity?.accountId != expectAccountId) {
      return;
    }
    if (identity == null && _pair == null) return;
    final generation = ++_generation;
    _pair = null;
    _reauthReason = reason;
    _signedOut = false;
    _rejectedRevision = -1;
    _rotatedRevision = null;
    _rotatedAfterRejection = false;
    _unreachableUntil = null;
    _provesUncommittedInstall = false;
    _loaded = true;
    _emit();
    await _withWriteLock(() async {
      if (generation != _generation) return;
      final current = identity;
      var durable = true;
      if (current == null) {
        durable = await _tryRemoveStoredEnvelope();
      } else {
        try {
          await _persist(_reauthEnvelope(current, reason));
        } on DecentOAuthSessionException {
          if (generation != _generation) return;
          durable = await _tryRemoveStoredEnvelope();
        }
      }
      await _discardStagedInstall();
      if (!durable) {
        if (generation != _generation) return;
        await _quarantineOrFail(
          generation,
          'the invalidated account session could not be removed',
        );
      }
    });
  }

  /// Fails with the typed storage failure that the invalidation is not
  /// durable, after recording the token-free quarantine marker when it can be
  /// acknowledged. Callers hold the write lock; this always throws.
  Future<Never> _quarantineOrFail(int generation, String detail) async {
    if (await _quarantineLocked(generation)) {
      throw DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        '$detail; the stored session is quarantined for the next start',
      );
    }
    throw DecentOAuthSessionException(
      DecentOAuthSessionErrorKind.storageFailure,
      '$detail and no durable quarantine marker is available',
    );
  }

  /// Reads the marker that guards the stored session. Callers hold the write
  /// lock. Any marker other than absent blocks stored session authority.
  Future<_SessionMarker> _observeMarkerLocked() async {
    final store = _quarantineStore;
    if (store == null) return _SessionMarker.absent;
    if (_marker != _SessionMarker.absent) return _marker;
    try {
      final stored = await store.read(key: kDecentOAuthQuarantineStoreKey);
      if (stored == null) return _SessionMarker.absent;
      _marker = switch (stored) {
        kDecentOAuthQuarantineRecord => _SessionMarker.quarantine,
        kDecentOAuthSignedOutStoreRecord => _SessionMarker.signedOut,
        _ => _SessionMarker.unknown,
      };
      return _marker;
    } on Object {
      // An unreadable marker is treated as present: trusting its absence is
      // exactly the replay this marker exists to prevent.
      _marker = _SessionMarker.unknown;
      return _marker;
    }
  }

  /// Records the token-free quarantine marker. Callers hold the write lock.
  /// False means nothing durable was written, so only this process failed
  /// closed and a later readable start is not claimed safe.
  Future<bool> _quarantineLocked(int generation) async {
    final store = _quarantineStore;
    if (store == null) return false;
    if (generation != _generation) return false;
    try {
      await store.write(
        key: kDecentOAuthQuarantineStoreKey,
        value: kDecentOAuthQuarantineRecord,
      );
      if (await store.read(key: kDecentOAuthQuarantineStoreKey) !=
          kDecentOAuthQuarantineRecord) {
        return false;
      }
    } on Object {
      return false;
    }
    _marker = _SessionMarker.quarantine;
    return true;
  }

  Future<bool> _recordSignedOutLocked(
    int generation, {
    required bool tombstoneStored,
  }) async {
    final store = _quarantineStore;
    final marker = await _observeMarkerLocked();
    if (marker == _SessionMarker.signedOut) return true;
    if (marker == _SessionMarker.unknown) return false;
    if (marker == _SessionMarker.absent && tombstoneStored) return true;
    if (store == null) return false;
    if (generation != _generation) return true;
    try {
      await store.write(
        key: kDecentOAuthQuarantineStoreKey,
        value: kDecentOAuthSignedOutStoreRecord,
      );
      if (await store.read(key: kDecentOAuthQuarantineStoreKey) !=
          kDecentOAuthSignedOutStoreRecord) {
        return false;
      }
    } on Object {
      return false;
    }
    _marker = _SessionMarker.signedOut;
    return true;
  }

  /// Lifts the marker of an explicit, verified replacement whose candidate is
  /// already durable. Callers hold the write lock. False means the marker could
  /// not be proven absent, so the candidate must not be published.
  Future<bool> _releaseQuarantineLocked(int generation) async {
    final store = _quarantineStore;
    if (store == null) return true;
    if (await _observeMarkerLocked() == _SessionMarker.absent) return true;
    if (generation != _generation) return false;
    try {
      await store.delete(key: kDecentOAuthQuarantineStoreKey);
      if (await store.read(key: kDecentOAuthQuarantineStoreKey) != null) {
        return false;
      }
    } on Object {
      return false;
    }
    if (generation != _generation) return false;
    _marker = _SessionMarker.absent;
    return true;
  }

  Future<bool> _tryRemoveStoredEnvelope() async {
    try {
      await _removeStoredEnvelope();
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _removeStoredEnvelope() async {
    try {
      await _store.delete(key: kDecentOAuthSessionStoreKey);
      if (await _store.read(key: kDecentOAuthSessionStoreKey) != null) {
        throw const DecentOAuthSessionException(
          DecentOAuthSessionErrorKind.storageFailure,
          'the invalidated account session is still stored',
        );
      }
    } on DecentOAuthSessionException {
      rethrow;
    } on Object {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the invalidated account session could not be removed',
      );
    }
  }

  /// Sends one account request with the current session.
  ///
  /// Renews once before dispatch when the pair is due or was rejected, shares
  /// that renewal with concurrent callers, and retries after a `401` only when
  /// the caller declared the request [replaySafe]. A `401` never replays a
  /// state-changing request on its own: the HTTP method is not evidence.
  Future<http.Response> send(
    http.BaseRequest Function() request, {
    bool replaySafe = false,
    bool Function()? stillAllowed,
    void Function()? onDispatch,
  }) async {
    final generation = _generation;
    final lease = await _lease(generation);
    _requireDispatchable(generation, stillAllowed);
    onDispatch?.call();
    var response = await _client.sendAuthenticated(
      request(),
      accessToken: lease.accessToken,
    );
    _requireDispatchable(generation, stillAllowed);
    if (response.statusCode != 401) return response;
    _rejectRevision(lease.revision);
    if (!replaySafe) return response;
    final retry = await _lease(generation);
    _requireDispatchable(generation, stillAllowed);
    onDispatch?.call();
    response = await _client.sendAuthenticated(
      request(),
      accessToken: retry.accessToken,
    );
    _requireDispatchable(generation, stillAllowed);
    if (response.statusCode == 401) _rejectRevision(retry.revision);
    return response;
  }

  Future<_SessionLease> _lease(int generation) async {
    var pair = _pair;
    if (pair == null) throw _unusable();
    if (_needsRenewal(pair)) {
      final observed = _revision;
      try {
        await _renew(observed);
      } on DecentOAuthSessionException catch (error) {
        if (error.kind != DecentOAuthSessionErrorKind.renewalUnavailable ||
            pair.isExpiredAt(clock.now()) ||
            _rejectedRevision >= observed) {
          rethrow;
        }
        return _SessionLease(pair.accessToken, observed);
      }
      if (generation != _generation) throw _superseded();
      pair = _pair;
      // A freshly issued pair is usable as long as it has not expired; falling
      // inside the renewal leeway only means it should be renewed again soon.
      if (pair == null || pair.isExpiredAt(clock.now())) throw _unusable();
    }
    return _SessionLease(pair.accessToken, _revision);
  }

  Future<void> _renew(int observedRevision) {
    if (_revision != observedRevision) return Future<void>.value();
    final inFlight = _renewal;
    if (inFlight != null) return inFlight;
    late final Future<void> attempt;
    attempt = _performRenewal(observedRevision).whenComplete(() {
      if (identical(_renewal, attempt)) _renewal = null;
    });
    _renewal = attempt;
    return attempt;
  }

  Future<void> _performRenewal(int observedRevision) async {
    final pair = _pair;
    final identity = _identity;
    if (pair == null || identity == null) throw _unusable();
    final generation = _generation;
    final forcedByRejection = _rejectedRevision >= observedRevision;
    if (!await _originAvailable(generation)) {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.renewalUnavailable,
        'the account origin is unreachable; the stored session is retained',
      );
    }

    await _withWriteLock(() async {
      _requireCurrent(generation, revision: observedRevision);
      await _persist(_interruptedEnvelope(identity));
    });
    // The marker write was awaited; a later signOut or install must not be
    // followed by a refresh that consumes the token of a dead session.
    _requireCurrent(generation, revision: observedRevision);

    final OAuthTokenPair renewed;
    try {
      renewed = await _client.refresh(pair.refreshToken);
    } on DecentOAuthException catch (error) {
      if (generation != _generation || observedRevision != _revision) {
        throw _superseded();
      }
      _requireReauthentication(
        error.kind == DecentOAuthErrorKind.tokenRejected
            ? DecentOAuthReauthenticationReason.rejected
            : DecentOAuthReauthenticationReason.interrupted,
      );
      throw _unusable();
    }
    try {
      await _withWriteLock(() async {
        _requireCurrent(generation, revision: observedRevision);
        await _persist(_activeEnvelope(identity, renewed));
      });
    } on DecentOAuthSessionException catch (error) {
      if (generation != _generation || observedRevision != _revision) {
        throw _superseded();
      }
      if (error.kind == DecentOAuthSessionErrorKind.storageFailure) {
        _requireReauthentication(DecentOAuthReauthenticationReason.interrupted);
      }
      rethrow;
    }
    _requireCurrent(generation, revision: observedRevision);
    _pair = renewed;
    _reauthReason = null;
    _revision++;
    _rejectedRevision = -1;
    _rotatedRevision = _revision;
    _rotatedAfterRejection = forcedByRejection;
    _unreachableUntil = null;
    _provesUncommittedInstall = false;
    _emit();
  }

  Future<bool> _originAvailable(int generation) async {
    final reachable = _originReachable;
    if (reachable == null) return true;
    if (_isCoolingDown) return false;
    bool available;
    try {
      available = await reachable();
    } on Object {
      available = false;
    }
    if (generation != _generation) return false;
    if (!available) {
      _unreachableUntil = clock.now().add(unreachableCooldown);
      _emit();
      return false;
    }
    _unreachableUntil = null;
    return true;
  }

  void _publishSignedOut() {
    _pair = null;
    _identity = null;
    _reauthReason = null;
    _signedOut = true;
    _rejectedRevision = -1;
    _rotatedRevision = null;
    _rotatedAfterRejection = false;
    _provesUncommittedInstall = false;
    _emit();
  }

  void _applyStored(String? stored) {
    _provesUncommittedInstall = false;
    if (stored == null) {
      _pair = null;
      _identity = null;
      _reauthReason = null;
      _signedOut = false;
      _emit();
      return;
    }
    final decoded = _decode(stored);
    final state = decoded?['state'];
    if (decoded == null || state is! String) {
      _requireReauthentication(
        DecentOAuthReauthenticationReason.unreadable,
        persist: false,
      );
      return;
    }
    switch (state) {
      case 'active':
        final identity = _decodeIdentity(decoded);
        final tokens = _decodeTokens(decoded);
        if (identity == null || tokens == null) {
          _requireReauthentication(
            DecentOAuthReauthenticationReason.unreadable,
            persist: false,
          );
          return;
        }
        _pair = tokens;
        _identity = identity;
        _reauthReason = null;
        _signedOut = false;
        _revision++;
        _rejectedRevision = -1;
        _rotatedRevision = null;
        _rotatedAfterRejection = false;
        _emit();
      case 'interrupted':
        _restoreReauthentication(
          DecentOAuthReauthenticationReason.interrupted,
          decoded,
        );
      case 'reauthenticationRequired':
        _restoreReauthentication(
          _decodeReason(decoded['reason']) ??
              DecentOAuthReauthenticationReason.rejected,
          decoded,
        );
      case 'signedOut':
        _publishSignedOut();
      case 'neverInstalled':
        _pair = null;
        _identity = null;
        _reauthReason = null;
        _signedOut = false;
        _provesUncommittedInstall = true;
        _emit();
      default:
        _requireReauthentication(
          DecentOAuthReauthenticationReason.unreadable,
          persist: false,
        );
    }
  }

  void _restoreReauthentication(
    DecentOAuthReauthenticationReason reason,
    Map<String, Object?> decoded,
  ) {
    _pair = null;
    _identity = _decodeIdentity(decoded);
    _reauthReason = reason;
    _signedOut = false;
    _rejectedRevision = -1;
    _rotatedRevision = null;
    _rotatedAfterRejection = false;
    _emit();
  }

  void _requireReauthentication(
    DecentOAuthReauthenticationReason reason, {
    bool persist = true,
  }) {
    final generation = ++_generation;
    _pair = null;
    _reauthReason = reason;
    _signedOut = false;
    _rejectedRevision = -1;
    _rotatedRevision = null;
    _rotatedAfterRejection = false;
    _unreachableUntil = null;
    _provesUncommittedInstall = false;
    _loaded = true;
    _emit();
    if (!persist) return;
    if (_identity == null) return;
    unawaited(
      _withWriteLock(() async {
        await _invalidateStoredLocked(generation, reason);
      }),
    );
  }

  /// Replaces the stored envelope with a token-free reauthentication record.
  /// That record is written even when no identity was ever published, so an
  /// unconfirmed candidate cannot outlive the start that refused it. When the
  /// write cannot be confirmed the envelope is removed, and when that fails too
  /// the independent quarantine marker keeps a later start from applying it.
  /// Callers hold the write lock. True means one of those durable effects was
  /// confirmed.
  Future<bool> _invalidateStoredLocked(
    int generation,
    DecentOAuthReauthenticationReason reason,
  ) async {
    if (generation != _generation) return false;
    try {
      await _persist(_reauthEnvelope(_identity, reason));
      return true;
    } on DecentOAuthSessionException {
      if (generation != _generation) return false;
    }
    if (await _tryRemoveStoredEnvelope()) return true;
    return _quarantineLocked(generation);
  }

  void _rejectRevision(int revision) {
    if (revision >= _rejectedRevision) _rejectedRevision = revision;
    final rotated = _rotatedRevision;
    if (rotated == null || revision < rotated || !_rotatedAfterRejection) {
      return;
    }
    _requireReauthentication(DecentOAuthReauthenticationReason.rejected);
  }

  void _requireDispatchable(int generation, bool Function()? stillAllowed) {
    if (generation != _generation ||
        (stillAllowed != null && !stillAllowed())) {
      throw _superseded();
    }
  }

  void _requireCurrent(int generation, {int? revision}) {
    if (generation != _generation ||
        (revision != null && revision != _revision)) {
      throw _superseded();
    }
  }

  DecentOAuthSessionException _unusable() {
    if (_reauthReason != null) {
      return const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.reauthenticationRequired,
        'the account session requires interactive sign-in',
      );
    }
    if (_pair != null) {
      return const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.renewalUnavailable,
        'the account session could not be renewed',
      );
    }
    return DecentOAuthSessionException(
      DecentOAuthSessionErrorKind.notSignedIn,
      'no account session is stored (${_state.name})',
    );
  }

  DecentOAuthSessionException _superseded() =>
      const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.superseded,
        'the account session changed before the request was sent',
      );

  void _emit() {
    if (_changes.isClosed) return;
    _changes.add(snapshot);
  }

  Future<T> _withWriteLock<T>(Future<T> Function() action) {
    final run = _writeLock.then((_) => action());
    _writeLock = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<String?> _readEnvelope() async {
    try {
      return await _store.read(key: kDecentOAuthSessionStoreKey);
    } on Object {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the stored account session could not be read before it was replaced',
      );
    }
  }

  Future<void> _writeEnvelope(String? envelope) async {
    if (envelope != null) {
      await _persist(envelope);
      return;
    }
    try {
      await _store.delete(key: kDecentOAuthSessionStoreKey);
      if (await _store.read(key: kDecentOAuthSessionStoreKey) != null) {
        throw const DecentOAuthSessionException(
          DecentOAuthSessionErrorKind.storageFailure,
          'the withdrawn account session was still stored',
        );
      }
    } on DecentOAuthSessionException {
      rethrow;
    } on Object {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the withdrawn account session could not be removed',
      );
    }
  }

  /// Writes a candidate that an interrupted or unconfirmed install may leave
  /// behind, together with the envelope it must fall back to.
  Future<void> _stageInstall(String? previous, String candidate) async {
    final staged = jsonEncode(<String, Object?>{
      'v': _envelopeVersion,
      'previous': _restorableEnvelope(previous),
      'candidate': candidate,
    });
    try {
      await _store.write(key: kDecentOAuthSessionStagedStoreKey, value: staged);
      if (await _store.read(key: kDecentOAuthSessionStagedStoreKey) != staged) {
        throw const DecentOAuthSessionException(
          DecentOAuthSessionErrorKind.storageFailure,
          'the prepared account session was not readable after it was written',
        );
      }
    } on DecentOAuthSessionException {
      rethrow;
    } on Object {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the prepared account session could not be persisted',
      );
    }
  }

  Future<void> _commitInstall(String candidate) async {
    await _persist(candidate);
    await _clearStagedInstall();
  }

  /// Reverts the authoritative envelope after a failed or withdrawn install.
  /// Callers hold the write lock.
  Future<void> _discardInstall(String? previous, int generation) async {
    final restored = await _tryWriteEnvelope(_restorableEnvelope(previous));
    if (generation != _generation) return;
    if (!restored) {
      // The prepared record still names the envelope this install replaced, so
      // it stays until a safe invalidation of the candidate is durable; a later
      // readable start can then finish the rollback itself.
      if (await _abandonUnprovenRollback()) await _discardStagedInstall();
      return;
    }
    final stagedCleared = await _clearStagedInstallVerified();
    if (generation != _generation) return;
    if (stagedCleared) await _restoreUninstalledProof(generation);
  }

  Future<bool> _tryWriteEnvelope(String? envelope) async {
    try {
      await _writeEnvelope(envelope);
      return true;
    } on Object {
      return false;
    }
  }

  void _withdrawUninstalledProof() {
    if (!_provesUncommittedInstall) return;
    _provesUncommittedInstall = false;
    _emit();
  }

  Future<bool> _clearStagedInstallVerified() async {
    try {
      await _clearStagedInstall();
      return true;
    } on Object {
      return _stagedInstallAbsent();
    }
  }

  Future<bool> _stagedInstallAbsent() async {
    try {
      return await _store.read(key: kDecentOAuthSessionStagedStoreKey) == null;
    } on Object {
      return false;
    }
  }

  Future<void> _restoreUninstalledProof(int generation) async {
    if (generation != _generation ||
        _pair != null ||
        _reauthReason != null ||
        _signedOut) {
      return;
    }
    final String? stored;
    final String? staged;
    try {
      stored = await _store.read(key: kDecentOAuthSessionStoreKey);
      staged = await _store.read(key: kDecentOAuthSessionStagedStoreKey);
    } on Object {
      return;
    }
    if (generation != _generation || staged != null) return;
    final decoded = stored == null ? null : _decode(stored);
    if (decoded == null || decoded['state'] != 'neverInstalled') return;
    _provesUncommittedInstall = true;
    _emit();
  }

  /// An unconfirmed install may already be durable and could not be rolled
  /// back, so no session authority is published and no proof is restored. The
  /// token-free quarantine marker keeps a later start from reading the
  /// unconfirmed candidate as a committed session; when even that marker cannot
  /// be written, only this process has failed closed and a later start is not
  /// claimed safe. True means one of those durable effects was confirmed, so
  /// the prepared record is no longer needed for a later start to recover.
  /// Callers hold the write lock.
  Future<bool> _abandonUnprovenRollback() async {
    const reason = DecentOAuthReauthenticationReason.unreadable;
    _requireReauthentication(reason, persist: false);
    return _invalidateStoredLocked(_generation, reason);
  }

  Future<void> _clearStagedInstall() async {
    try {
      await _store.delete(key: kDecentOAuthSessionStagedStoreKey);
      if (await _store.read(key: kDecentOAuthSessionStagedStoreKey) != null) {
        throw const DecentOAuthSessionException(
          DecentOAuthSessionErrorKind.storageFailure,
          'the prepared account session is still stored',
        );
      }
    } on DecentOAuthSessionException {
      rethrow;
    } on Object {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the prepared account session could not be removed',
      );
    }
  }

  Future<void> _discardStagedInstall() async {
    try {
      await _clearStagedInstall();
    } on Object {
      return;
    }
  }

  /// Resolves a prepared install before the authoritative envelope is trusted.
  ///
  /// A staged candidate that the authoritative envelope has not moved past is
  /// rolled back to the envelope the install replaced, so a write that applied
  /// without a confirmed acknowledgement never becomes a session. A missing
  /// authoritative envelope is never reconstructed from the prepared record.
  Future<String?> _recoverStagedInstall() async {
    final staged = await _readStaged();
    final stored = await _readEnvelope();
    if (staged == null) return stored;
    final record = _decodeStaged(staged);
    if (record == null) {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the prepared account session is unreadable',
      );
    }
    if (stored == null) {
      await _discardStagedInstall();
      return null;
    }
    if (stored != record.candidate) {
      await _clearStagedInstall();
      return stored;
    }
    final previous = record.previous;
    await _writeEnvelope(previous);
    await _clearStagedInstall();
    return previous;
  }

  Future<String?> _readStaged() async {
    try {
      return await _store.read(key: kDecentOAuthSessionStagedStoreKey);
    } on Object {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the prepared account session could not be read',
      );
    }
  }

  static String? _restorableEnvelope(String? stored) =>
      stored != null && _decode(stored) != null ? stored : null;

  static _StagedInstall? _decodeStaged(String staged) {
    try {
      final decoded = jsonDecode(staged);
      if (decoded is! Map<String, Object?>) return null;
      if (decoded['v'] != _envelopeVersion) return null;
      final candidate = decoded['candidate'];
      if (candidate is! String) return null;
      final previous = decoded['previous'];
      if (previous is! String?) return null;
      return _StagedInstall(previous: previous, candidate: candidate);
    } on FormatException {
      return null;
    }
  }

  Future<void> _persist(String envelope) async {
    try {
      await _store.write(key: kDecentOAuthSessionStoreKey, value: envelope);
      final readBack = await _store.read(key: kDecentOAuthSessionStoreKey);
      if (readBack != envelope) {
        throw const DecentOAuthSessionException(
          DecentOAuthSessionErrorKind.storageFailure,
          'the account session was not readable after it was written',
        );
      }
    } on DecentOAuthSessionException {
      rethrow;
    } on Object {
      throw const DecentOAuthSessionException(
        DecentOAuthSessionErrorKind.storageFailure,
        'the account session could not be persisted',
      );
    }
  }

  static void _checkSession(DecentOAuthSession session) {
    final tokens = session.tokens;
    if (tokens.accessToken.isEmpty || tokens.refreshToken.isEmpty) {
      throw ArgumentError.value(session, 'session', 'must carry a token pair');
    }
    if (tokens.isExpiredAt(clock.now())) {
      throw ArgumentError.value(
        session,
        'session',
        'must not already be expired',
      );
    }
    if (session.identity.accountId.trim().isEmpty) {
      throw ArgumentError.value(
        session,
        'session',
        'must carry a verified account identifier',
      );
    }
  }

  static String _envelope(Map<String, Object?> fields) =>
      jsonEncode(<String, Object?>{'v': _envelopeVersion, ...fields});

  static String _activeEnvelope(
    DecentAccountIdentity identity,
    OAuthTokenPair tokens,
  ) => _envelope(<String, Object?>{
    'state': 'active',
    ..._identityFields(identity),
    'accessToken': tokens.accessToken,
    'refreshToken': tokens.refreshToken,
    'expiresAt': tokens.expiresAt.toUtc().toIso8601String(),
  });

  /// Records that a refresh may already have consumed the refresh token. It
  /// deliberately carries no token, so it can never replay one.
  static String _interruptedEnvelope(DecentAccountIdentity identity) =>
      _envelope(<String, Object?>{
        'state': 'interrupted',
        ..._identityFields(identity),
      });

  /// A record that interactive sign-in is required. It carries no token, so it
  /// can never be replayed, and it carries no identity when this process never
  /// published one.
  static String _reauthEnvelope(
    DecentAccountIdentity? identity,
    DecentOAuthReauthenticationReason reason,
  ) => _envelope(<String, Object?>{
    'state': 'reauthenticationRequired',
    'reason': reason.name,
    if (identity != null) ..._identityFields(identity),
  });

  /// Records that no session has ever been installed for this store. It
  /// carries no credential and is replaced by the first committed install.
  static String _uninstalledEnvelope() =>
      _envelope(<String, Object?>{'state': 'neverInstalled'});

  static Map<String, Object?> _identityFields(DecentAccountIdentity identity) {
    final email = identity.email;
    return <String, Object?>{'accountId': identity.accountId, 'email': ?email};
  }

  static Map<String, Object?>? _decode(String stored) {
    try {
      final decoded = jsonDecode(stored);
      if (decoded is! Map<String, Object?>) return null;
      return decoded['v'] == _envelopeVersion ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static DecentAccountIdentity? _decodeIdentity(Map<String, Object?> decoded) {
    final accountId = decoded['accountId'];
    if (accountId is! String || accountId.trim().isEmpty) return null;
    final email = decoded['email'];
    if (email != null && email is! String) return null;
    return DecentAccountIdentity(
      accountId: accountId,
      email: email is String && email.trim().isNotEmpty ? email : null,
    );
  }

  static OAuthTokenPair? _decodeTokens(Map<String, Object?> decoded) {
    final accessToken = decoded['accessToken'];
    final refreshToken = decoded['refreshToken'];
    final expiresAt = decoded['expiresAt'];
    if (accessToken is! String || accessToken.isEmpty) return null;
    if (refreshToken is! String || refreshToken.isEmpty) return null;
    if (expiresAt is! String) return null;
    final parsed = DateTime.tryParse(expiresAt);
    if (parsed == null) return null;
    return OAuthTokenPair(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: parsed,
    );
  }

  static DecentOAuthReauthenticationReason? _decodeReason(Object? value) {
    for (final reason in DecentOAuthReauthenticationReason.values) {
      if (reason.name == value) return reason;
    }
    return null;
  }
}

class _SessionLease {
  const _SessionLease(this.accessToken, this.revision);

  final String accessToken;
  final int revision;
}

class _StagedInstall {
  const _StagedInstall({required this.previous, required this.candidate});

  final String? previous;
  final String candidate;
}

enum _SessionMarker { absent, quarantine, signedOut, unknown }
