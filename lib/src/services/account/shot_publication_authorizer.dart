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

class SkinHostContextRegistry {
  final Map<String, int> _ports = {};

  void register(String nonce, int port) {
    if (nonce.isNotEmpty) _ports[nonce] = port;
  }

  void unregister(String nonce) => _ports.remove(nonce);

  bool isCurrent(String? nonce, int? activePort) =>
      nonce != null &&
      nonce.isNotEmpty &&
      activePort != null &&
      _ports[nonce] == activePort;
}

class ShotPublicationAuthorizer {
  final ShotPublicationGrantStore _grants;
  final SkinHostContextRegistry _contexts;
  final ShotPublicationPrompt _prompt;
  final Future<String?> Function() _currentAccountId;
  final int? Function() _activeSkinPort;
  final ProxyCaller? Function(String token) _resolveToken;
  final DateTime Function() _now;
  final Duration denialCooldown;
  final Logger _log = Logger('ShotPublication');

  final Map<String, DateTime> _deniedAt = {};
  bool _promptPending = false;

  ShotPublicationAuthorizer({
    required this._grants,
    required this._contexts,
    required this._prompt,
    required this._currentAccountId,
    required this._activeSkinPort,
    required this._resolveToken,
    DateTime Function()? now,
    this.denialCooldown = const Duration(seconds: 10),
  }) : _now = now ?? DateTime.now;

  Future<void> authorize({
    required String token,
    required String? hostContext,
    required String serial,
    required String shotId,
  }) async {
    final caller = _resolveToken(token);
    if (caller == null || !_isSkin(caller.id)) {
      throw ShotPublicationNotPermittedException();
    }
    final accountId = await _currentAccountId();
    if (accountId == null || accountId.isEmpty) {
      throw ShotPublicationChangedException();
    }

    if (_inHostContext(hostContext) &&
        await _exerciseGrant(token, caller, accountId, hostContext)) {
      _log.info('caller=${caller.id} published with a persistent grant');
      return;
    }

    if (_promptPending || _coolingDown(caller.id)) {
      throw ShotPublicationBusyException();
    }
    final offerAlwaysAllow = _inHostContext(hostContext);
    final ShotPublicationChoice? choice;
    _promptPending = true;
    try {
      choice = await _prompt(
        ShotPublicationPromptDetails(
          skinLabel: caller.label ?? 'A skin',
          serial: serial,
          shotId: shotId,
          offerAlwaysAllow: offerAlwaysAllow,
        ),
      );
    } finally {
      _promptPending = false;
    }

    if (choice == null || choice == ShotPublicationChoice.deny) {
      _deniedAt[caller.id] = _now();
      _log.info('caller=${caller.id} publication denied');
      throw ShotPublicationDeniedException();
    }
    await _requireUnchanged(token, caller, accountId);
    if (choice == ShotPublicationChoice.alwaysAllow &&
        offerAlwaysAllow &&
        _inHostContext(hostContext)) {
      await _grants.grant(
        skinKey: caller.id,
        skinLabel: caller.label ?? caller.id,
        accountId: accountId,
      );
      _log.info('caller=${caller.id} granted persistent publication');
    }
  }

  Future<bool> _exerciseGrant(
    String token,
    ProxyCaller caller,
    String accountId,
    String? hostContext,
  ) async {
    final generation = _grants.generation;
    if (!await _grants.has(caller.id, accountId)) return false;
    if (generation != _grants.generation || !_inHostContext(hostContext)) {
      return false;
    }
    await _requireUnchanged(token, caller, accountId);
    return true;
  }

  Future<void> _requireUnchanged(
    String token,
    ProxyCaller caller,
    String accountId,
  ) async {
    if (_resolveToken(token)?.id != caller.id ||
        await _currentAccountId() != accountId) {
      throw ShotPublicationChangedException();
    }
  }

  bool _inHostContext(String? hostContext) =>
      _contexts.isCurrent(hostContext, _activeSkinPort());

  bool _coolingDown(String callerId) {
    final deniedAt = _deniedAt[callerId];
    return deniedAt != null && _now().difference(deniedAt) < denialCooldown;
  }

  static bool _isSkin(String callerId) =>
      callerId.startsWith('skin:') && callerId.length > 5;
}
