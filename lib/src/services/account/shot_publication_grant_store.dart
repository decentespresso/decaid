import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;

@immutable
class ShotPublicationGrant {
  final String skinKey;
  final String skinLabel;
  final String accountId;

  const ShotPublicationGrant({
    required this.skinKey,
    required this.skinLabel,
    required this.accountId,
  });

  Map<String, String> toJson() => {
    'skin': skinKey,
    'label': skinLabel,
    'account': accountId,
  };

  static ShotPublicationGrant? fromJson(Object? value) {
    if (value is! Map) return null;
    final skin = value['skin'];
    final label = value['label'];
    final account = value['account'];
    if (skin is! String || label is! String || account is! String) return null;
    if (skin.isEmpty || account.isEmpty) return null;
    return ShotPublicationGrant(
      skinKey: skin,
      skinLabel: label,
      accountId: account,
    );
  }
}

class ShotPublicationGrantStore extends ChangeNotifier {
  static const storageKey = 'shot_publication_grants';

  final CredentialStore _credentialStore;

  List<ShotPublicationGrant>? _grants;
  Future<void> _tail = Future<void>.value();
  int _generation = 0;

  ShotPublicationGrantStore({required this._credentialStore});

  int get generation => _generation;

  Future<bool> has(String skinKey, String accountId) => _serialize(() async {
    final grants = await _load();
    return grants.any((g) => g.skinKey == skinKey && g.accountId == accountId);
  });

  Future<List<ShotPublicationGrant>> list(String accountId) =>
      _serialize(() async {
        final grants = await _load();
        return List.unmodifiable(grants.where((g) => g.accountId == accountId));
      });

  Future<void> grant({
    required String skinKey,
    required String skinLabel,
    required String accountId,
  }) async {
    await _serialize(() async {
      final grants = await _load();
      final updated = [
        for (final g in grants)
          if (g.skinKey != skinKey || g.accountId != accountId) g,
        ShotPublicationGrant(
          skinKey: skinKey,
          skinLabel: skinLabel,
          accountId: accountId,
        ),
      ];
      await _persist(updated);
    });
    notifyListeners();
  }

  Future<void> revoke(String skinKey, String accountId) async {
    _generation++;
    await _serialize(() async {
      final grants = await _load();
      await _persist([
        for (final g in grants)
          if (g.skinKey != skinKey || g.accountId != accountId) g,
      ]);
    });
    notifyListeners();
  }

  Future<void> clear() async {
    _generation++;
    await _serialize(() async {
      _grants = null;
      await _credentialStore.delete(key: storageKey);
      _grants = const [];
    });
    notifyListeners();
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

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
