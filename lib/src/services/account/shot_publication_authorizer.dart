import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';

enum ShotPublicationChoice { publishOnce, alwaysAllow, deny }

class ShotPublicationPromptDetails {
  final String skinLabel;
  final String serial;
  final String shotId;
  final bool offerAlwaysAllow;

  const ShotPublicationPromptDetails({
    required this.skinLabel,
    required this.serial,
    required this.shotId,
    required this.offerAlwaysAllow,
  });
}

typedef ShotPublicationPrompt = Future<ShotPublicationChoice?> Function(
  ShotPublicationPromptDetails,
);

sealed class ShotPublicationException implements Exception {
  String get code;

  @override
  String toString() => 'ShotPublicationException: $code';
}

class ShotPublicationNotPermittedException extends ShotPublicationException {
  @override
  String get code => 'not_permitted';
}

class ShotPublicationDeniedException extends ShotPublicationException {
  @override
  String get code => 'denied';
}

class ShotPublicationBusyException extends ShotPublicationException {
  @override
  String get code => 'busy';
}

class ShotPublicationUnavailableException extends ShotPublicationException {
  @override
  String get code => 'confirmation_unavailable';
}

class ShotPublicationChangedException extends ShotPublicationException {
  @override
  String get code => 'authorization_changed';
}

class ShotPublicationOutcomeUnknownException extends ShotPublicationException {
  @override
  String get code => 'outcome_unknown';
}

/// The active embedded skin serving view the host derives from its own state.
///
/// [installationId] is the host-owned installation identity of the installed
/// skin. It is null when the served skin has no reliable installation record.
@immutable
class ShotPublicationHostView {
  final String skinKey;
  final String skinLabel;
  final String? installationId;
  final int port;
  final int servingGeneration;

  const ShotPublicationHostView({
    required this.skinKey,
    required this.skinLabel,
    required this.installationId,
    required this.port,
    required this.servingGeneration,
  });

  bool matches(ShotPublicationHostView other) =>
      skinKey == other.skinKey &&
      installationId == other.installationId &&
      port == other.port &&
      servingGeneration == other.servingGeneration;
}

/// A live embedded WebView document session, minted by the native host.
///
/// [isLive] is true while the same controller, view and document/navigation
/// generation that received the native message are still current.
class ShotPublicationHostSession {
  ShotPublicationHostSession({
    required this.port,
    required bool Function() isLive,
    this.boundView,
  }) : _liveProbe = isLive;

  final int port;
  final bool Function() _liveProbe;
  final ShotPublicationHostView? boundView;

  bool get isLive => _liveProbe();
}

/// Single-use authorization bound to one exact publication operation.
///
/// Minted only by [ShotPublicationAuthorizer]. The proxy claims it once and
/// re-checks it synchronously immediately before the upstream send.
class ShotPublicationAuthorization {
  ShotPublicationAuthorization._({
    required this.skinKey,
    required this.serial,
    required this.shotId,
    required this.accountId,
    required this.accountGeneration,
    required this.grantGeneration,
    required this.usedGrant,
    required this.installationId,
    required this.httpToken,
    required this.hostSession,
    required this.hostView,
    required this._stillAuthorized,
  });

  final String skinKey;
  final String serial;
  final String shotId;
  final String accountId;
  final int accountGeneration;
  final int grantGeneration;
  final bool usedGrant;
  final String? installationId;
  final String? httpToken;
  final ShotPublicationHostSession? hostSession;
  final ShotPublicationHostView? hostView;
  final bool Function() _stillAuthorized;

  bool _claimed = false;
  bool _dispatched = false;
  bool _invalidated = false;

  bool get dispatched => _dispatched;
  bool get invalidated => _invalidated;

  void claim() {
    if (_claimed) throw ShotPublicationChangedException();
    _claimed = true;
  }

  /// Synchronous pre-send fence. Once a send has started the captured
  /// authorization no longer changes the outcome of that request.
  bool checkBeforeDispatch() {
    if (_dispatched) return true;
    if (_invalidated) return false;
    if (!_stillAuthorized()) {
      _invalidated = true;
      return false;
    }
    return true;
  }

  void markDispatched() {
    _dispatched = true;
  }

  void invalidate() {
    _invalidated = true;
  }
}

class ShotPublicationAuthorizer {
  final ShotPublicationGrantStore _grants;
  final ShotPublicationPrompt _prompt;
  final Future<String?> Function() _currentAccountId;
  final int Function() _accountGeneration;
  final ProxyCaller? Function(String token) _resolveToken;
  final ShotPublicationHostView? Function() _activeHostView;
  final DateTime Function() _now;
  final Duration denialCooldown;
  final Logger _log = Logger('ShotPublication');

  final Map<String, DateTime> _deniedAt = {};
  bool _promptPending = false;

  ShotPublicationAuthorizer({
    required this._grants,
    required this._prompt,
    required this._currentAccountId,
    required this._accountGeneration,
    required this._resolveToken,
    required this._activeHostView,
    DateTime Function()? now,
    this.denialCooldown = const Duration(seconds: 10),
  }) : _now = now ?? DateTime.now;

  /// Resolves the live host view for [session] without prompting.
  ///
  /// Throws [ShotPublicationChangedException] when the embedded session is no
  /// longer the active live skin view.
  ShotPublicationHostView observeHostView(ShotPublicationHostSession session) {
    final view = _resolveSessionView(session);
    if (view == null) throw ShotPublicationChangedException();
    return view;
  }

  ShotPublicationHostView? _resolveSessionView(
    ShotPublicationHostSession session,
  ) {
    if (!session.isLive) return null;
    final active = _activeHostView();
    if (active == null || active.port != session.port) return null;
    final bound = session.boundView;
    if (bound == null) return active;
    if (bound.port != session.port || bound.skinKey != active.skinKey) {
      return null;
    }
    if (bound.servingGeneration != active.servingGeneration) return null;
    final installationId = bound.installationId;
    if (installationId != null && active.installationId != installationId) {
      return null;
    }
    if (installationId == null) {
      return ShotPublicationHostView(
        skinKey: bound.skinKey,
        skinLabel: bound.skinLabel,
        installationId: null,
        port: bound.port,
        servingGeneration: bound.servingGeneration,
      );
    }
    return active;
  }

  /// Captures the currently served host view for a trusted document commit.
  ShotPublicationHostView? captureHostView(int port) {
    final view = _activeHostView();
    if (view == null || view.port != port) return null;
    return view;
  }

  /// HTTP callers are confirmation-only: they can never use or create a
  /// persistent grant and no request header is treated as host authority.
  Future<ShotPublicationAuthorization> authorizeFromHttp({
    required String token,
    required String callerId,
    required String serial,
    required String shotId,
  }) async {
    final caller = _resolveToken(token);
    if (caller == null || caller.id != callerId || !_isSkin(caller.id)) {
      throw ShotPublicationNotPermittedException();
    }
    return _authorize(
      skinKey: caller.id,
      skinLabel: caller.label ?? 'A skin',
      serial: serial,
      shotId: shotId,
      hostSession: null,
      hostView: null,
      httpToken: token,
      installationId: null,
      allowPersistent: false,
    );
  }

  /// Host bridge callers were verified by native origin and main-frame
  /// provenance; [session] belongs to the live embedded skin view.
  Future<ShotPublicationAuthorization> authorizeFromHost({
    required ShotPublicationHostSession session,
    required String serial,
    required String shotId,
  }) async {
    final view = observeHostView(session);
    if (!_isSkin(view.skinKey)) {
      throw ShotPublicationNotPermittedException();
    }
    final installationId = view.installationId;
    return _authorize(
      skinKey: view.skinKey,
      skinLabel: view.skinLabel,
      serial: serial,
      shotId: shotId,
      hostSession: session,
      hostView: view,
      httpToken: null,
      installationId: installationId,
      allowPersistent: installationId != null,
    );
  }

  Future<ShotPublicationAuthorization> _authorize({
    required String skinKey,
    required String skinLabel,
    required String serial,
    required String shotId,
    required ShotPublicationHostSession? hostSession,
    required ShotPublicationHostView? hostView,
    required String? httpToken,
    required String? installationId,
    required bool allowPersistent,
  }) async {
    if (!_isSkin(skinKey)) throw ShotPublicationNotPermittedException();
    final accountId = await _currentAccountId();
    if (accountId == null || accountId.isEmpty) {
      throw ShotPublicationChangedException();
    }
    final accountGeneration = _accountGeneration();
    if (hostSession != null &&
        hostView != null &&
        !_hostContextUnchanged(hostSession, hostView)) {
      throw ShotPublicationChangedException();
    }

    final grantEligible =
        allowPersistent &&
        installationId != null &&
        hostSession != null &&
        hostView != null;
    if (grantEligible) {
      final grantGeneration = _grants.generation;
      if (await _grants.has(skinKey, installationId, accountId) &&
          grantGeneration == _grants.generation &&
          _hostContextUnchanged(hostSession, hostView)) {
        await _requireUnchanged(
          skinKey: skinKey,
          accountId: accountId,
          accountGeneration: accountGeneration,
          httpToken: httpToken,
          hostSession: hostSession,
          hostView: hostView,
          expectedGrantGeneration: grantGeneration,
        );
        _log.info('caller=$skinKey published with a persistent grant');
        return _mint(
          skinKey: skinKey,
          skinLabel: skinLabel,
          serial: serial,
          shotId: shotId,
          accountId: accountId,
          accountGeneration: accountGeneration,
          grantGeneration: grantGeneration,
          usedGrant: true,
          installationId: installationId,
          httpToken: httpToken,
          hostSession: hostSession,
          hostView: hostView,
        );
      }
    }

    if (_promptPending || _coolingDown(skinKey)) {
      throw ShotPublicationBusyException();
    }
    final offerAlwaysAllow = grantEligible;
    final promptGrantGeneration = _grants.generation;
    final ShotPublicationChoice? choice;
    _promptPending = true;
    try {
      choice = await _prompt(
        ShotPublicationPromptDetails(
          skinLabel: skinLabel,
          serial: serial,
          shotId: shotId,
          offerAlwaysAllow: offerAlwaysAllow,
        ),
      );
    } finally {
      _promptPending = false;
    }

    if (choice == null || choice == ShotPublicationChoice.deny) {
      _deniedAt[skinKey] = _now();
      _log.info('caller=$skinKey publication denied');
      throw ShotPublicationDeniedException();
    }
    await _requireUnchanged(
      skinKey: skinKey,
      accountId: accountId,
      accountGeneration: accountGeneration,
      httpToken: httpToken,
      hostSession: hostSession,
      hostView: hostView,
      expectedGrantGeneration: promptGrantGeneration,
    );
    if (installationId != null &&
        choice == ShotPublicationChoice.alwaysAllow &&
        offerAlwaysAllow) {
      await _grants.grant(
        skinKey: skinKey,
        skinLabel: skinLabel,
        accountId: accountId,
        installationId: installationId,
      );
      await _requireUnchanged(
        skinKey: skinKey,
        accountId: accountId,
        accountGeneration: accountGeneration,
        httpToken: httpToken,
        hostSession: hostSession,
        hostView: hostView,
        expectedGrantGeneration: promptGrantGeneration,
      );
      _log.info('caller=$skinKey granted persistent publication');
    }
    return _mint(
      skinKey: skinKey,
      skinLabel: skinLabel,
      serial: serial,
      shotId: shotId,
      accountId: accountId,
      accountGeneration: accountGeneration,
      grantGeneration: promptGrantGeneration,
      usedGrant: false,
      installationId: installationId,
      httpToken: httpToken,
      hostSession: hostSession,
      hostView: hostView,
    );
  }

  ShotPublicationAuthorization _mint({
    required String skinKey,
    required String skinLabel,
    required String serial,
    required String shotId,
    required String accountId,
    required int accountGeneration,
    required int grantGeneration,
    required bool usedGrant,
    required String? installationId,
    required String? httpToken,
    required ShotPublicationHostSession? hostSession,
    required ShotPublicationHostView? hostView,
  }) {
    final capturedInstallation = installationId;
    return ShotPublicationAuthorization._(
      skinKey: skinKey,
      serial: serial,
      shotId: shotId,
      accountId: accountId,
      accountGeneration: accountGeneration,
      grantGeneration: grantGeneration,
      usedGrant: usedGrant,
      installationId: capturedInstallation,
      httpToken: httpToken,
      hostSession: hostSession,
      hostView: hostView,
      stillAuthorized: () {
        if (_accountGeneration() != accountGeneration) return false;
        if (_grants.generation != grantGeneration) return false;
        if (httpToken != null) {
          final caller = _resolveToken(httpToken);
          if (caller == null || caller.id != skinKey) return false;
        }
        if (hostSession != null && hostView != null) {
          if (!_hostContextUnchanged(hostSession, hostView)) return false;
          if (usedGrant) {
            if (capturedInstallation == null ||
                !_grants.hasCached(skinKey, capturedInstallation, accountId)) {
              return false;
            }
          }
        }
        return true;
      },
    );
  }

  Future<void> _requireUnchanged({
    required String skinKey,
    required String accountId,
    required int accountGeneration,
    required String? httpToken,
    required ShotPublicationHostSession? hostSession,
    required ShotPublicationHostView? hostView,
    required int expectedGrantGeneration,
  }) async {
    if (_grants.generation != expectedGrantGeneration) {
      throw ShotPublicationChangedException();
    }
    if (_accountGeneration() != accountGeneration) {
      throw ShotPublicationChangedException();
    }
    if (await _currentAccountId() != accountId) {
      throw ShotPublicationChangedException();
    }
    if (_grants.generation != expectedGrantGeneration) {
      throw ShotPublicationChangedException();
    }
    if (_accountGeneration() != accountGeneration) {
      throw ShotPublicationChangedException();
    }
    if (httpToken != null) {
      final caller = _resolveToken(httpToken);
      if (caller == null || caller.id != skinKey) {
        throw ShotPublicationChangedException();
      }
    }
    if (hostSession != null &&
        hostView != null &&
        !_hostContextUnchanged(hostSession, hostView)) {
      throw ShotPublicationChangedException();
    }
  }

  bool _hostContextUnchanged(
    ShotPublicationHostSession session,
    ShotPublicationHostView view,
  ) {
    if (!session.isLive) return false;
    if (view.port != session.port) return false;
    final current = _resolveSessionView(session);
    return current != null && current.matches(view);
  }

  bool _coolingDown(String callerId) {
    final deniedAt = _deniedAt[callerId];
    return deniedAt != null && _now().difference(deniedAt) < denialCooldown;
  }

  static bool _isSkin(String callerId) =>
      callerId.startsWith('skin:') && callerId.length > 5;
}
