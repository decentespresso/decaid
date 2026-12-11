import 'package:hive_ce_flutter/adapters.dart';
import 'package:reaprime/src/services/storage/kv_store_service.dart';

void ensureFlutterTypeAdaptersRegistered() {
  for (final TypeAdapter adapter in [ColorAdapter(), TimeOfDayAdapter()]) {
    if (!Hive.isAdapterRegistered(adapter.typeId)) {
      Hive.registerAdapter(adapter);
    }
  }
}

class HiveStoreService implements KeyValueStoreService {
  final String defaultNamespace;
  final Map<String, Box> _boxes = {};
  final Map<String, Box> _canonicalBoxes = {};
  HiveStoreService({required this.defaultNamespace});

  @override
  Future<bool> delete({String? namespace, required String key}) async {
    final box = await _getOrCreateNamespace(namespace ?? defaultNamespace);
    await box.delete(key);
    return true;
  }

  @override
  Future<Object?> get({String? namespace, required String key}) async {
    final box = await _getOrCreateNamespace(namespace ?? defaultNamespace);
    return await box.get(key);
  }

  @override
  Future<void> initialize() async {
    final box = await Hive.openBox(defaultNamespace);
    _boxes["default"] = box;
    _canonicalBoxes[defaultNamespace.toLowerCase()] = box;
  }

  @override
  Future<List<String>> keys({String? namespace}) async {
    final box = await _getOrCreateNamespace(namespace ?? defaultNamespace);
    return box.keys.map((e) => e.toString()).toList();
  }

  @override
  Future<void> set({
    String? namespace,
    required String key,
    required Object value,
  }) async {
    final box = await _getOrCreateNamespace(namespace ?? defaultNamespace);
    await box.put(key, value);
  }

  @override
  List<String> get namespaces {
    final result = <String>[];
    final identities = <String>{};
    void addNamespace(String namespace) {
      final identity = namespaceIdentity(namespace);
      if (identities.add(identity)) {
        result.add(namespace == 'default' ? defaultNamespace : namespace);
      }
    }

    addNamespace('default');
    for (final namespace in _boxes.keys) {
      addNamespace(namespace);
    }
    for (final identity in _canonicalBoxes.keys) {
      final canonicalIdentity = identity.toLowerCase();
      if (identities.add(canonicalIdentity)) {
        result.add(canonicalIdentity);
      }
    }
    return result;
  }

  @override
  Future<Map<String, Object>> getAll({String? namespace}) async {
    final box = await _getOrCreateNamespace(namespace ?? defaultNamespace);
    final result = <String, Object>{};
    for (final key in box.keys) {
      final value = box.get(key);
      if (value != null) {
        result[key.toString()] = value;
      }
    }
    return result;
  }

  @override
  String namespaceIdentity(String namespace) =>
      (namespace == 'default' ? defaultNamespace : namespace).toLowerCase();

  Future<List<String>> keysForCanonicalIdentity(String identity) async =>
      (await _getOrCreateCanonicalIdentity(identity)).keys
          .map((e) => e.toString())
          .toList();

  Future<Object?> getForCanonicalIdentity(String identity, String key) async =>
      (await _getOrCreateCanonicalIdentity(identity)).get(key);

  Future<void> setForCanonicalIdentity(
    String identity,
    String key,
    Object value,
  ) async {
    await (await _getOrCreateCanonicalIdentity(identity)).put(key, value);
  }

  Future<Box> _getOrCreateCanonicalIdentity(String identity) async =>
      _canonicalBoxes[identity] ??= await Hive.openBox(identity);

  Future<Box> _getOrCreateNamespace(String namespace) async =>
      _boxes[namespace] ??= await Hive.openBox(namespaceIdentity(namespace));
}
