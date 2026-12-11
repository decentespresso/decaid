import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:reaprime/src/util/safe_path.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';

class OwnershipCommitRevoked implements Exception {
  static const marker = 'REVOKED_OWNERSHIP_COMMIT';

  const OwnershipCommitRevoked();

  @override
  String toString() => '$marker: authorization was revoked';
}

class PluginStorageOwnershipRecord {
  final String pluginId;
  final String namespace;

  const PluginStorageOwnershipRecord({
    required this.pluginId,
    required this.namespace,
  });

  Map<String, String> toJson() => {
    'pluginId': pluginId,
    'namespace': namespace,
  };
}

class PluginStorageOwnershipRegistry {
  static const schemaVersion = 1;
  static const defaultPreferencesKey = 'plugin.storage.ownership.v1';
  static const reservedNamespaces = {
    'kvstore',
    'secure',
    'credentials',
    'credentialstore',
    'securecredentials',
    'secure_credentials',
  };

  final String Function(String namespace) namespaceIdentity;
  final String preferencesKey;
  final StoragePublicationSerializer? serializePublication;
  SharedPreferences? _preferences;
  final Map<String, PluginStorageOwnershipRecord> _recordsByNamespace = {};
  final Map<String, String> _namespaceByPlugin = {};
  bool _initialized = false;
  Object? _initializationError;
  Future<void> _commitQueue = Future<void>.value();

  PluginStorageOwnershipRegistry({
    required this.namespaceIdentity,
    this.preferencesKey = defaultPreferencesKey,
    this._preferences,
    this.serializePublication,
  });

  bool get isInitialized => _initialized;

  bool get isReady => _initialized && _initializationError == null;

  Object? get initializationError => _initializationError;

  Set<String> get ownedNamespaces => Set.unmodifiable(_recordsByNamespace.keys);

  List<PluginStorageOwnershipRecord> get records =>
      List.unmodifiable(_recordsByNamespace.values);

  Future<void> initialize() async {
    if (_initializationError case final error?) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    if (_initialized) return;
    try {
      _preferences ??= await SharedPreferences.getInstance();
      final raw = _preferences!.getString(preferencesKey);
      if (raw != null) _loadRecords(raw);
      _initialized = true;
    } catch (error) {
      _initializationError = error;
      rethrow;
    }
  }

  String? ownerForNamespace(String namespace) =>
      ownerForPluginNamespace(namespace);

  String? ownerForPluginNamespace(String namespace) {
    final canonical = _canonicalNamespace(namespace);
    if (canonical == null) return null;
    return ownerForCanonicalNamespace(canonical);
  }

  String? ownerForCanonicalNamespace(String namespace) =>
      _recordsByNamespace[namespace.toLowerCase()]?.pluginId;

  PluginStorageOwnershipRecord? recordForCanonicalNamespace(String namespace) =>
      _recordsByNamespace[namespace.toLowerCase()];

  String namespaceForPlugin(String pluginId) {
    _validatePluginId(pluginId);
    final resolved = namespaceIdentity(pluginId);
    if (!isSafePathComponent(resolved)) {
      throw FormatException('Invalid storage namespace for plugin "$pluginId"');
    }
    final namespace = resolved.toLowerCase();
    _validateNamespace(namespace);
    return namespace;
  }

  PluginStorageOwnershipRecord validateExplicit({
    required String pluginId,
    required String namespace,
  }) {
    _validatePluginId(pluginId);
    final expected = namespaceForPlugin(pluginId);
    final rawNamespace = namespace.toLowerCase();
    final canonical = rawNamespace == expected
        ? rawNamespace
        : namespaceIdentity(namespace).toLowerCase();
    if (!isSafePathComponent(canonical)) {
      throw FormatException('Invalid storage namespace "$namespace"');
    }
    _validateNamespace(canonical);
    if (canonical != expected) {
      throw FormatException(
        'Storage namespace "$namespace" is not owned by plugin "$pluginId"',
      );
    }
    return PluginStorageOwnershipRecord(
      pluginId: pluginId,
      namespace: expected,
    );
  }

  Future<void> registerInstalled(String pluginId) async {
    _ensureInitialized();
    await _commit(() => [...records, _recordForPlugin(pluginId)]);
  }

  Future<void> registerExplicit({
    required String pluginId,
    required String namespace,
  }) async {
    _ensureInitialized();
    await _commit(
      () => [
        ...records,
        validateExplicit(pluginId: pluginId, namespace: namespace),
      ],
    );
  }

  List<PluginStorageOwnershipRecord> validateClaims(
    Iterable<PluginStorageOwnershipRecord> claims,
  ) {
    _ensureInitialized();
    final validated = claims
        .map(
          (claim) => validateExplicit(
            pluginId: claim.pluginId,
            namespace: claim.namespace,
          ),
        )
        .toList(growable: false);
    return _normalizeClaims([...records, ...validated]);
  }

  Future<void> commitExplicit(
    Iterable<PluginStorageOwnershipRecord> claims, {
    Future<bool> Function()? commitGuard,
  }) async {
    _ensureInitialized();
    final pending = claims
        .map(
          (claim) => validateExplicit(
            pluginId: claim.pluginId,
            namespace: claim.namespace,
          ),
        )
        .toList(growable: false);
    if (pending.isEmpty) return;
    await _commit(() => [...records, ...pending], commitGuard: commitGuard);
  }

  Future<void> reconcileInstalled(Iterable<String> pluginIds) async {
    _ensureInitialized();
    final pluginIdsSnapshot = pluginIds.toList(growable: false);
    await _commit(
      () => [
        ...records,
        for (final pluginId in pluginIdsSnapshot) _recordForPlugin(pluginId),
      ],
    );
  }

  List<Map<String, String>> metadata() => [
    for (final record in records) record.toJson(),
  ];

  PluginStorageOwnershipRecord _recordForPlugin(String pluginId) =>
      PluginStorageOwnershipRecord(
        pluginId: pluginId,
        namespace: namespaceForPlugin(pluginId),
      );

  void _loadRecords(String raw) {
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (error) {
      throw FormatException('Invalid plugin storage ownership record: $error');
    }
    if (decoded is! Map || decoded['version'] != schemaVersion) {
      throw const FormatException(
        'Unsupported plugin storage ownership record',
      );
    }
    final rawRecords = decoded['records'];
    if (rawRecords is! List) {
      throw const FormatException(
        'Plugin storage ownership records are invalid',
      );
    }
    final parsed = <PluginStorageOwnershipRecord>[];
    for (final entry in rawRecords) {
      if (entry is! Map ||
          entry['pluginId'] is! String ||
          entry['namespace'] is! String) {
        throw const FormatException(
          'Plugin storage ownership entry is invalid',
        );
      }
      parsed.add(
        validateExplicit(
          pluginId: entry['pluginId'] as String,
          namespace: entry['namespace'] as String,
        ),
      );
    }
    _replace(_normalizeClaims(parsed));
  }

  List<PluginStorageOwnershipRecord> _normalizeClaims(
    Iterable<PluginStorageOwnershipRecord> candidate,
  ) {
    final normalized = <String, PluginStorageOwnershipRecord>{};
    final byPlugin = <String, String>{};
    for (final validated in candidate) {
      final previousOwner = normalized[validated.namespace]?.pluginId;
      if (previousOwner != null && previousOwner != validated.pluginId) {
        throw FormatException(
          'Storage namespace "${validated.namespace}" is claimed by '
          'both "$previousOwner" and "${validated.pluginId}"',
        );
      }
      final previousNamespace = byPlugin[validated.pluginId];
      if (previousNamespace != null &&
          previousNamespace != validated.namespace) {
        throw FormatException(
          'Plugin "${validated.pluginId}" claims multiple storage namespaces',
        );
      }
      normalized[validated.namespace] = validated;
      byPlugin[validated.pluginId] = validated.namespace;
    }
    return normalized.values.toList(growable: false);
  }

  Future<void> _commit(
    Iterable<PluginStorageOwnershipRecord> Function() candidate, {
    Future<bool> Function()? commitGuard,
  }) {
    final previous = _commitQueue;
    final next = Completer<void>();
    _commitQueue = next.future;
    return previous
        .then((_) async {
          final normalized = _normalizeClaims(candidate());
          Future<void> persist() async {
            if (commitGuard != null && !await commitGuard()) {
              throw const OwnershipCommitRevoked();
            }
            await _persist(normalized);
            _replace(normalized);
          }

          final serializer = serializePublication;
          if (serializer == null) {
            await persist();
          } else {
            final nextByNamespace = {
              for (final record in normalized)
                record.namespace: record.pluginId,
            };
            final changedNamespaces =
                {..._recordsByNamespace.keys, ...nextByNamespace.keys}
                    .where(
                      (namespace) =>
                          _recordsByNamespace[namespace]?.pluginId !=
                          nextByNamespace[namespace],
                    )
                    .toSet();
            await serializer(changedNamespaces, persist);
          }
        })
        .whenComplete(() {
          next.complete();
        });
  }

  void _replace(Iterable<PluginStorageOwnershipRecord> records) {
    _recordsByNamespace
      ..clear()
      ..addEntries(records.map((record) => MapEntry(record.namespace, record)));
    _namespaceByPlugin
      ..clear()
      ..addEntries(
        records.map((record) => MapEntry(record.pluginId, record.namespace)),
      );
  }

  String? _canonicalNamespace(String namespace) {
    if (!isSafePathComponent(namespace)) return null;
    final canonical = namespaceIdentity(namespace).toLowerCase();
    if (!isSafePathComponent(canonical)) return null;
    return canonical;
  }

  void _validateNamespace(String namespace) {
    if (reservedNamespaces.contains(namespace)) {
      throw FormatException('Reserved storage namespace "$namespace"');
    }
  }

  void _validatePluginId(String pluginId) {
    if (!isSafePathComponent(pluginId)) {
      throw FormatException('Invalid plugin id "$pluginId"');
    }
  }

  Future<void> _persist(Iterable<PluginStorageOwnershipRecord> records) async {
    final encoded = jsonEncode({
      'version': schemaVersion,
      'records': records.map((record) => record.toJson()).toList(),
    });
    final saved = await _preferences!.setString(preferencesKey, encoded);
    if (!saved) throw StateError('Failed to persist plugin storage ownership');
  }

  void _ensureInitialized() {
    if (!_initialized) {
      throw StateError('Plugin storage ownership registry is not initialized');
    }
  }
}
