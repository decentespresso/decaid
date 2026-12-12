import 'credential_store.dart';

class LazyCredentialStore implements CredentialStore {
  LazyCredentialStore(this._create);

  final Future<CredentialStore> Function() _create;
  Future<CredentialStore>? _store;

  Future<CredentialStore> _get() {
    final existing = _store;
    if (existing != null) return existing;
    final future = _create();
    _store = future;
    future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_store, future)) _store = null;
      },
    );
    return future;
  }

  @override
  Future<String?> read({required String key}) async =>
      (await _get()).read(key: key);

  @override
  Future<void> write({required String key, required String value}) async =>
      (await _get()).write(key: key, value: value);

  @override
  Future<void> delete({required String key}) async =>
      (await _get()).delete(key: key);
}
