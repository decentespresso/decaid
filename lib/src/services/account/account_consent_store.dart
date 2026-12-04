import 'dart:convert';

import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;

enum AccountConsentDecision { allowed, denied }

class AccountConsentStore {
  final CredentialStore _credentialStore;
  final String _storageKey;

  Map<String, AccountConsentDecision>? _decisions;
  Future<void> _tail = Future<void>.value();
  int _resetGeneration = 0;

  AccountConsentStore({
    required this._credentialStore,
    this._storageKey = 'account_proxy_consent',
  });

  int get resetGeneration => _resetGeneration;

  Future<AccountConsentDecision?> read(String key) => _serialize(() async {
    await _loadIfNeeded();
    return _decisions![key];
  });

  Future<void> write(String key, AccountConsentDecision decision) =>
      _serialize(() async {
        await _loadIfNeeded();
        final updated = {..._decisions!, key: decision};
        await _persist(updated);
        _decisions = updated;
      });

  /// Drops the remembered decision for [key], so the next request asks again.
  Future<void> forget(String key) => _serialize(() async {
    await _loadIfNeeded();
    if (!_decisions!.containsKey(key)) return;
    final updated = {..._decisions!}..remove(key);
    await _persist(updated);
    _decisions = updated;
  });

  Future<bool> writeIfCurrent(
    String key,
    AccountConsentDecision decision, {
    required int resetGeneration,
  }) => _serialize(() async {
    if (resetGeneration != _resetGeneration) return false;
    await _loadIfNeeded();
    if (resetGeneration != _resetGeneration) return false;
    final updated = {..._decisions!, key: decision};
    await _persist(updated);
    _decisions = updated;
    return resetGeneration == _resetGeneration;
  });

  Future<void> reset() {
    _resetGeneration++;
    return _serialize(() async {
      _decisions = null;
      await _credentialStore.delete(key: _storageKey);
      final remaining = await _credentialStore.read(key: _storageKey);
      if (remaining != null) {
        throw StateError('account consent decisions survived reset');
      }
      _decisions = const {};
    });
  }

  Future<void> _loadIfNeeded() async {
    if (_decisions != null) return;

    final raw = await _credentialStore.read(key: _storageKey);
    if (raw == null || raw.isEmpty) {
      _decisions = const {};
      return;
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        _decisions = const {};
        return;
      }
      final loaded = <String, AccountConsentDecision>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String || entry.value is! String) continue;
        final decision = switch (entry.value as String) {
          'allowed' => AccountConsentDecision.allowed,
          'denied' => AccountConsentDecision.denied,
          _ => null,
        };
        if (decision != null) loaded[entry.key as String] = decision;
      }
      _decisions = loaded;
    } on FormatException {
      _decisions = const {};
    }
  }

  Future<void> _persist(Map<String, AccountConsentDecision> decisions) {
    return _credentialStore.write(
      key: _storageKey,
      value: jsonEncode(
        decisions.map((key, decision) => MapEntry(key, decision.name)),
      ),
    );
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
