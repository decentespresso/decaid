import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;

@immutable
class ShotPublicationGrant {
  final String skinKey;
  final String skinLabel;
  final String accountId;
  final String installationId;

  const ShotPublicationGrant({
    required this.skinKey,
    required this.skinLabel,
    required this.accountId,
    required this.installationId,
  });

  Map<String, String> toJson() => {
    'skin': skinKey,
    'label': skinLabel,
    'account': accountId,
    'install': installationId,
  };

  static ShotPublicationGrant? fromJson(Object? value) {
    if (value is! Map) return null;
    final skin = value['skin'];
    final label = value['label'];
    final account = value['account'];
    final installation = value['install'];
    if (skin is! String ||
        label is! String ||
        account is! String ||
        installation is! String) {
      return null;
    }
    if (skin.isEmpty || account.isEmpty || installation.isEmpty) return null;
    return ShotPublicationGrant(
      skinKey: skin,
      skinLabel: label,
      accountId: account,
      installationId: installation,
    );
  }
}

class ShotPublicationGrantStore extends ChangeNotifier {
  static const storageKey = 'shot_publication_grants';

  final CredentialStore _credentialStore;

  List<ShotPublicationGrant>? _grants;
  Future<void> _tail = Future<void>.value();
  final Set<String> _disabled = <String>{};
  final Set<String> _pendingRevokes = <String>{};
  final Map<String, String> _persistenceErrors = <String, String>{};
  int _generation = 0;

  ShotPublicationGrantStore({required this._credentialStore});

  int get generation => _generation;

  String? get persistenceError =>
      _persistenceErrors.isEmpty ? null : _persistenceErrors.values.first;

  bool isRevocationPending(String skinKey, String accountId) =>
      _pendingRevokes.contains(_revocationKey(skinKey, accountId));

  Future<bool> has(String skinKey, String installationId, String accountId) =>
      _serialize(() async {
        if (_disabled.contains(_revocationKey(skinKey, accountId))) {
          return false;
        }
        final grants = await _load();
        return grants.any(
          (g) =>
              g.skinKey == skinKey &&
              g.installationId == installationId &&
              g.accountId == accountId,
        );
      });

  bool hasCached(String skinKey, String installationId, String accountId) {
    if (_disabled.contains(_revocationKey(skinKey, accountId))) return false;
    final grants = _grants;
    if (grants == null) return false;
    return grants.any(
      (g) =>
          g.skinKey == skinKey &&
          g.installationId == installationId &&
          g.accountId == accountId,
    );
  }

  Future<List<ShotPublicationGrant>> list(String accountId) =>
      _serialize(() async {
        final grants = await _load();
        return List.unmodifiable(grants.where((g) => g.accountId == accountId));
      });

  Future<void> grant({
    required String skinKey,
    required String skinLabel,
    required String accountId,
    required String installationId,
  }) async {
    if (skinKey.isEmpty || accountId.isEmpty || installationId.isEmpty) {
      throw ArgumentError(
        'a publication grant needs a skin, account and '
        'installation',
      );
    }
    final revokeKey = _revocationKey(skinKey, accountId);
    if (_pendingRevokes.contains(revokeKey)) return;
    final expectedGeneration = _generation;
    await _serialize(() async {
      if (expectedGeneration != _generation) return;
      final grants = await _load();
      final updated = [
        for (final g in grants)
          if (g.skinKey != skinKey || g.accountId != accountId) g,
        ShotPublicationGrant(
          skinKey: skinKey,
          skinLabel: skinLabel,
          accountId: accountId,
          installationId: installationId,
        ),
      ];
      await _persist(updated);
    });
    notifyListeners();
  }

  Future<void> revoke(String skinKey, String accountId) {
    return _startRevoke(skinKey, accountId);
  }

  Future<void> retryRevoke(String skinKey, String accountId) {
    final key = _revocationKey(skinKey, accountId);
    if (!_pendingRevokes.contains(key)) return Future<void>.value();
    return _startRevoke(skinKey, accountId);
  }

  Future<void> _startRevoke(String skinKey, String accountId) async {
    final key = _revocationKey(skinKey, accountId);
    _generation++;
    _disabled.add(key);
    _pendingRevokes.add(key);
    notifyListeners();
    try {
      await _serialize(() async {
        final grants = await _load();
        await _persist([
          for (final g in grants)
            if (g.skinKey != skinKey || g.accountId != accountId) g,
        ]);
      });
      _pendingRevokes.remove(key);
      _disabled.remove(key);
      _persistenceErrors.remove(key);
      notifyListeners();
    } catch (error) {
      _persistenceErrors[key] =
          'Could not save revocation. This permission may return after restart '
          'until you retry.';
      notifyListeners();
      rethrow;
    }
  }

  /// Drops grants whose skin is no longer installed at that installation.
  Future<void> reconcileInstallations(
    Map<String, String> activeInstallations,
  ) async {
    final cached = _grants;
    final staleCached =
        cached != null &&
        cached.any((g) => activeInstallations[g.skinKey] != g.installationId);
    if (staleCached) _generation++;
    final pending = _serialize(() async {
      final grants = await _load();
      final kept = [
        for (final g in grants)
          if (activeInstallations[g.skinKey] == g.installationId) g,
      ];
      if (kept.length == grants.length) return;
      _generation++;
      await _persist(kept);
    });
    notifyListeners();
    await pending;
  }

  Future<void> clear() async {
    _generation++;
    _disabled.clear();
    _pendingRevokes.clear();
    _persistenceErrors.clear();
    _grants = const [];
    final pending = _serialize(() async {
      await _credentialStore.delete(key: storageKey);
      _grants = const [];
    });
    notifyListeners();
    await pending;
  }

  Future<List<ShotPublicationGrant>> _load() async {
    final cached = _grants;
    if (cached != null) return cached;
    final raw = await _credentialStore.read(key: storageKey);
    var loaded = const <ShotPublicationGrant>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          loaded = [
            for (final item in decoded) ?ShotPublicationGrant.fromJson(item),
          ];
        }
      } on FormatException {
        loaded = const [];
      }
    }
    return _grants = loaded;
  }

  Future<void> _persist(List<ShotPublicationGrant> grants) async {
    await _credentialStore.write(
      key: storageKey,
      value: jsonEncode([for (final g in grants) g.toJson()]),
    );
    _grants = List.unmodifiable(grants);
  }

  String _revocationKey(String skinKey, String accountId) =>
      '$skinKey\u0000$accountId';

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
