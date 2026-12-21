import 'dart:async';
import 'dart:convert';

import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/services/storage/kv_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_limits.dart';
import 'package:reaprime/src/util/incremental_json_parser.dart';

final kvStoreExtensionAuthorizationZoneKey = Object();
final kvStoreCurrentAuthorizationZoneKey = Object();
final kvStoreRestoreSafetyZoneKey = Object();
final kvStoreRestorationLeaseZoneKey = Object();
final kvStoreExecutionGuardZoneKey = Object();
final kvStoreMutationDispatchedZoneKey = Object();
final kvStoreMutationSettledZoneKey = Object();
final kvStoreOwnershipSnapshotZoneKey = Object();
final kvStoreOmissionZoneKey = Object();

class InvalidPluginStorageOwnershipClaims implements Exception {
  const InvalidPluginStorageOwnershipClaims();
}

typedef PluginStorageMaintenance = Future<T> Function<T>(
  Set<String> pluginIds,
  Future<T> Function() action, {
  Future<bool> Function(String pluginId)? reloadEligibility,
  Future<bool> Function()? safetyCheck,
  Future<bool> Function()? preRetirementRevalidation,
  void Function(T value)? onActionCommitted,
  RestorationLease? restorationLease,
});

class KvStoreExportSection implements DataExportSection {
  final KeyValueStoreService _store;
  final DataTransferLimits _limits;
  final StorageOperationCoordinator _coordinator;
  final DeviceOperationAdmission? admission;
  final KeyValueStoreService? _pluginStore;
  final PluginStorageOwnershipRegistry? _ownership;
  final PluginStorageMaintenance? runtimeMaintenance;

  KvStoreExportSection({
    required this._store,
    this._limits = const DataTransferLimits(),
    required this._coordinator,
    this.admission,
    this._pluginStore,
    this._ownership,
    this.runtimeMaintenance,
  });

  bool get _authorized =>
      Zone.current[kvStoreExtensionAuthorizationZoneKey] as bool? ?? true;

  Future<bool> Function()? get _currentAuthorization =>
      Zone.current[kvStoreCurrentAuthorizationZoneKey]
          as Future<bool> Function()?;

  RestorationLease? get _restorationLease =>
      Zone.current[kvStoreRestorationLeaseZoneKey] as RestorationLease?;

  Future<bool> Function()? get _executionGuard =>
      Zone.current[kvStoreExecutionGuardZoneKey] as Future<bool> Function()?;

  void Function()? get _mutationDispatched =>
      Zone.current[kvStoreMutationDispatchedZoneKey] as void Function()?;

  void Function()? get _mutationSettled =>
      Zone.current[kvStoreMutationSettledZoneKey] as void Function()?;

  void Function(String omission)? get _omissionSink =>
      Zone.current[kvStoreOmissionZoneKey] as void Function(String)?;

  Future<bool> Function()? get _restoreSafety =>
      Zone.current[kvStoreRestoreSafetyZoneKey] as Future<bool> Function()?;

  List<PluginStorageOwnershipRecord> get _ownershipView {
    final scoped = Zone.current[kvStoreOwnershipSnapshotZoneKey];
    if (scoped is List<PluginStorageOwnershipRecord>) return scoped;
    final ownership = _ownership;
    if (ownership == null) return const [];
    if (!ownership.isReady) {
      throw StateError('Plugin storage ownership is not ready');
    }
    return ownership.records;
  }

  List<PluginStorageOwnershipRecord> captureOwnershipSnapshot() =>
      List.unmodifiable(_ownershipView);

  @override
  String get filename => 'store.json';

  bool get hasOwnedPluginStorage => _ownershipView.isNotEmpty;

  @override
  Future<void> exportJson(JsonSink output) async {
    final ownershipView = _ownershipView;
    output.writeRaw('{"namespaces":{');
    var firstNamespace = true;
    final namespaces =
        <String, (KeyValueStoreService store, String access, String output)>{};
    for (final namespace in _store.namespaces) {
      if (_isSecureNamespace(_store.namespaceIdentity(namespace))) continue;
      if (!_isProtected(namespace) || _authorized) {
        final identity = _store.namespaceIdentity(namespace);
        namespaces.putIfAbsent(identity, () => (_store, namespace, namespace));
      }
    }
    final pluginStore = _pluginStore ?? _store;
    for (final record in ownershipView) {
      if (!_authorized) continue;
      final namespace = record.pluginId;
      final identity = pluginStore.namespaceIdentity(namespace);
      namespaces[identity] = (pluginStore, namespace, identity);
    }
    for (final entry in namespaces.values) {
      final namespace = entry.$2;
      final store = entry.$1;
      output.writeRaw(firstNamespace ? '' : ',');
      _writeKey(output, entry.$3);
      output.writeRaw(':{');
      var firstKey = true;
      final keys = store is HiveStoreService
          ? await store.keysForCanonicalIdentity(entry.$3)
          : await store.keys(namespace: namespace);
      for (final key in keys) {
        final value = store is HiveStoreService
            ? await store.getForCanonicalIdentity(entry.$3, key)
            : await store.get(namespace: namespace, key: key);
        if (value == null) continue;
        final encodedValue = jsonEncode(value);
        final parser = IncrementalJsonParser(
          eventDepth: _limits.maxNestingDepth + 1,
          maxValueBytes: _limits.maxRecordBytes,
          maxKeyBytes: _limits.maxKeyBytes,
          maxNestingDepth: _limits.maxNestingDepth,
        );
        parser.feed('{"":{"":{"":$encodedValue}}}');
        parser.finish();
        output.writeRaw(firstKey ? '' : ',');
        _writeKey(output, key);
        output.writeRaw(':');
        output.writeRaw(encodedValue);
        firstKey = false;
      }
      output.writeRaw('}');
      firstNamespace = false;
    }
    output.writeRaw('}');
    final metadata = _authorized
        ? [for (final record in ownershipView) record.toJson()]
        : const <Map<String, String>>[];
    if (metadata.isNotEmpty) {
      output.writeRaw(',"ownership":');
      output.writeRaw(jsonEncode(metadata));
    }
    if (!_authorized && ownershipView.isNotEmpty) {
      const omission = 'protected_plugin_storage';
      _omissionSink?.call(omission);
      output.writeRaw(',"omissions":["$omission"]');
    }
    output.writeRaw('}');
  }

  KeyValueStoreService _storeForNamespace(
    String namespace, [
    Iterable<PluginStorageOwnershipRecord>? claims,
  ]) {
    final ownership = _ownership;
    if (ownership != null &&
        (_ownerForNamespace(namespace, claims ?? const []) != null)) {
      return _pluginStore ?? _store;
    }
    return _store;
  }

  String _identityForNamespace(
    String namespace, [
    Iterable<PluginStorageOwnershipRecord>? claims,
  ]) {
    final owner = _ownerRecordForNamespace(namespace, claims ?? const []);
    if (owner != null) return owner.namespace;
    final store = _storeForNamespace(namespace, claims);
    return store.namespaceIdentity(namespace);
  }

  void _writeKey(JsonSink output, String key) {
    final encoded = jsonEncode(key);
    final byteLength = encoded.runes.fold(
      0,
      (length, rune) => length + utf8CodePointByteLength(rune),
    );
    if (byteLength > _limits.maxKeyBytes) {
      throw StateError('Encoded KV key exceeds ${_limits.maxKeyBytes} bytes.');
    }
    output.writeRaw(encoded);
  }

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async {
    final namespaces = await validateJson(input);
    final validatedClaims = await _validateOwnershipMetadata(input);
    final identities = namespaces
        .map((namespace) => _identityForNamespace(namespace, validatedClaims))
        .toSet();
    final pluginIds = _authorized
        ? {
            ...validatedClaims.map((claim) => claim.pluginId),
            for (final namespace in namespaces)
              ?_ownerForNamespace(namespace, validatedClaims),
          }
        : <String>{};
    final containsProtectedStorage =
        validatedClaims.isNotEmpty ||
        namespaces.any(
          (namespace) =>
              _isProtected(namespace) ||
              _pendingOwner(namespace, validatedClaims) != null,
        );
    Future<bool> currentMutationGuard() async {
      final authorization = _currentAuthorization;
      if (containsProtectedStorage &&
          authorization != null &&
          !await authorization()) {
        return false;
      }
      final execution = _executionGuard;
      return execution == null || await execution();
    }

    Future<SectionImportResult> restore() async {
      final authorization = _currentAuthorization;
      if (containsProtectedStorage &&
          authorization != null &&
          !await authorization()) {
        throw const StorageOperationException(StorageErrorCode.maintenance);
      }
      final safety = _restoreSafety;
      if (containsProtectedStorage && safety != null && !await safety()) {
        throw const StorageOperationException(StorageErrorCode.maintenance);
      }
      return _coordinator.runMaintenance(identities, () async {
        final currentSafety = _restoreSafety;
        if (containsProtectedStorage &&
            currentSafety != null &&
            !await currentSafety()) {
          throw const StorageOperationException(StorageErrorCode.maintenance);
        }
        final currentAuthorization = _currentAuthorization;
        if (containsProtectedStorage &&
            currentAuthorization != null &&
            !await currentAuthorization()) {
          throw const StorageOperationException(StorageErrorCode.maintenance);
        }
        if (_authorized) {
          final ownership = _ownership;
          if (ownership != null && validatedClaims.isNotEmpty) {
            if (!await currentMutationGuard()) {
              throw const StorageOperationException(
                StorageErrorCode.maintenance,
              );
            }
            _mutationDispatched?.call();
            try {
              await ownership.commitExplicit(
                validatedClaims,
                commitGuard: currentMutationGuard,
              );
            } on OwnershipCommitRevoked {
              throw const StorageOperationException(
                StorageErrorCode.maintenance,
              );
            } finally {
              _mutationSettled?.call();
            }
          }
        } else if (validatedClaims.isNotEmpty) {
          throw const StorageOperationException(StorageErrorCode.maintenance);
        }
        final ownershipSnapshot = captureOwnershipSnapshot();
        return runZoned(
          () => _restore(input, strategy, namespaces, validatedClaims),
          zoneValues: {kvStoreOwnershipSnapshotZoneKey: ownershipSnapshot},
        );
      });
    }

    RestorationLease? ownedLease;
    final scopedLease = _restorationLease;
    if (scopedLease != null &&
        (admission == null || !admission!.ownsRestorationLease(scopedLease))) {
      throw const StorageOperationException(StorageErrorCode.maintenance);
    }
    if (runtimeMaintenance == null &&
        admission != null &&
        scopedLease == null) {
      final result = admission!.tryAcquireRestoration();
      if (result.isRefused) {
        throw const StorageOperationException(StorageErrorCode.maintenance);
      }
      ownedLease = result.value;
    }
    try {
      final maintenance = runtimeMaintenance;
      if (maintenance == null || pluginIds.isEmpty) return await restore();
      final currentAuthorization = _currentAuthorization;
      final safety = _restoreSafety;
      SectionImportResult? committed;
      try {
        return await maintenance(
          pluginIds,
          restore,
          restorationLease: _restorationLease,
          reloadEligibility: (_) async =>
              (currentAuthorization == null || await currentAuthorization()) &&
              (safety == null || !containsProtectedStorage || await safety()),
          safetyCheck: containsProtectedStorage ? safety : null,
          preRetirementRevalidation: currentMutationGuard,
          onActionCommitted: (value) => committed = value,
        );
      } catch (error) {
        if (committed == null) rethrow;
        return SectionImportResult(
          imported: committed!.imported,
          skipped: committed!.skipped,
          errors: [
            ...committed!.errors,
            'Plugin storage was restored, but plugin reload failed: $error',
          ],
          warnings: committed!.warnings,
        );
      }
    } finally {
      if (ownedLease != null) admission!.release(ownedLease);
    }
  }

  Future<SectionImportResult> _restore(
    SectionJsonInput input,
    ConflictStrategy strategy,
    Set<String> namespaces,
    List<PluginStorageOwnershipRecord> validatedClaims,
  ) async {
    int imported = 0;
    int skipped = 0;
    final errors = SectionImportErrors();
    if (await _hasOmissions(input)) {
      errors.add('Some data was omitted from this section.');
    }
    final executionGuard = _executionGuard;
    if (executionGuard != null && !await executionGuard()) {
      throw StateError('Import execution was cancelled');
    }
    final protectedNamespaces = {
      for (final namespace in namespaces)
        if (_isProtected(namespace) ||
            _pendingOwner(namespace, validatedClaims) != null)
          namespace,
    };
    final ownershipSnapshot =
        Zone.current[kvStoreOwnershipSnapshotZoneKey]
            as List<PluginStorageOwnershipRecord>?;
    if (!_authorized &&
        (protectedNamespaces.isNotEmpty || validatedClaims.isNotEmpty)) {
      errors.add('Protected plugin storage was not imported.');
    }

    final seen = <String>{};
    await for (final event in input.valuesAtDepth(3)) {
      if (event.keys.length == 2 && event.keys[0] == 'ownership') {
        continue;
      }
      if (event.keys.length != 3 || event.keys[0] != 'namespaces') {
        errors.add('Unexpected store entry structure in store.json');
        continue;
      }
      if (executionGuard != null && !await executionGuard()) {
        if (imported > 0 || skipped > 0) {
          errors.add(
            'Import execution was cancelled before all records were restored.',
          );
          break;
        }
        throw StateError('Import execution was cancelled');
      }
      final namespace = event.keys[1];
      final key = event.keys[2];
      if (!StorageOperationCoordinator.isValidKey(key)) {
        errors.add(
          'Skipped $namespace/$key: ${StorageErrorCode.invalidKey.message}',
        );
        continue;
      }
      final identity = _identityForNamespace(namespace, validatedClaims);
      final deduplicationKey = '$identity\u0000$key';
      if (!seen.add(deduplicationKey)) continue;
      if (!_authorized &&
          (_isProtected(namespace) ||
              _pendingOwner(namespace, validatedClaims) != null)) {
        continue;
      }
      final protectedNamespace = protectedNamespaces.contains(namespace);
      try {
        final store = _storeForNamespace(namespace, validatedClaims);
        final identity = _identityForNamespace(namespace, validatedClaims);
        final storageNamespace = _namespaceArgumentForNamespace(
          namespace,
          validatedClaims,
        );
        final existing = store is HiveStoreService
            ? await store.getForCanonicalIdentity(identity, key)
            : await store.get(namespace: storageNamespace, key: key);
        if (executionGuard != null && !await executionGuard()) {
          if (imported > 0 || skipped > 0) {
            errors.add(
              'Import execution was cancelled before all records were restored.',
            );
            break;
          }
          throw StateError('Import execution was cancelled');
        }
        final currentAuthorization = _currentAuthorization;
        if (protectedNamespace &&
            currentAuthorization != null &&
            !await currentAuthorization()) {
          if (imported > 0 || skipped > 0) {
            errors.add(
              'Import authorization was revoked before all records were restored.',
            );
            break;
          }
          throw StateError('Import authorization was revoked');
        }
        if (ownershipSnapshot != null &&
            !_sameOwnershipSnapshot(
              ownershipSnapshot,
              _ownership?.records ?? const [],
            )) {
          errors.add(
            'Plugin storage ownership changed during import; retry the import.',
          );
          break;
        }
        if (executionGuard != null && !await executionGuard()) {
          if (imported > 0 || skipped > 0) {
            errors.add(
              'Import execution was cancelled before all records were restored.',
            );
            break;
          }
          throw StateError('Import execution was cancelled');
        }
        if (existing != null && strategy == ConflictStrategy.skip) {
          skipped++;
        } else {
          _mutationDispatched?.call();
          try {
            if (store is HiveStoreService) {
              await store.setForCanonicalIdentity(identity, key, event.value!);
            } else {
              await store.set(
                namespace: storageNamespace,
                key: key,
                value: event.value!,
              );
            }
          } finally {
            _mutationSettled?.call();
          }
          imported++;
        }
      } catch (e) {
        errors.add('Failed to import $namespace/$key: $e');
      }
    }

    return SectionImportResult(
      imported: imported,
      skipped: skipped,
      errors: errors.toList(),
    );
  }

  Future<Set<String>> validateJson(SectionJsonInput input) async {
    if (await input.open() != JsonContainerKind.object) {
      throw const JsonStreamFormatException(
        'store.json must contain a root object.',
      );
    }

    var sawNamespaces = false;
    var ownershipShapeError = false;
    var omissionsShapeError = false;
    final namespaces = <String>{};
    String? shapeError;
    await for (final _ in input.valuesAtDepth(
      3,
      onValueStart: (depth, keys, containerKind) {
        if (depth == 1 && keys.length == 1 && keys.first == 'namespaces') {
          sawNamespaces = true;
          if (containerKind != JsonContainerKind.object) {
            shapeError = '"namespaces" must be an object.';
          }
        }
        if (depth == 2 && keys.length == 2 && keys.first == 'namespaces') {
          namespaces.add(keys[1]);
          if (containerKind != JsonContainerKind.object) {
            shapeError = 'Every namespace value must be an object.';
          }
        }
        if (depth == 1 && keys.length == 1 && keys.first == 'ownership') {
          if (containerKind != JsonContainerKind.array) {
            ownershipShapeError = true;
          }
        }
        if (depth == 1 && keys.length == 1 && keys.first == 'omissions') {
          if (containerKind != JsonContainerKind.array) {
            omissionsShapeError = true;
          }
        }
      },
    )) {}

    if (!sawNamespaces) {
      throw const JsonStreamFormatException(
        'store.json must contain "namespaces".',
      );
    }
    if (shapeError != null) throw JsonStreamFormatException(shapeError!);
    if (ownershipShapeError) {
      throw const JsonStreamFormatException('"ownership" must be an array.');
    }
    if (omissionsShapeError) {
      throw const JsonStreamFormatException('"omissions" must be an array.');
    }
    await _validateOmissions(input);
    await _validateOwnershipMetadata(input);
    return namespaces;
  }

  Future<bool> _hasOmissions(SectionJsonInput input) async {
    var hasOmissions = false;
    var count = 0;
    await for (final event in input.valuesAtDepth(
      2,
      onValueStart: (depth, keys, containerKind) {
        if (depth == 1 &&
            keys.length == 1 &&
            keys.first == 'omissions' &&
            containerKind != JsonContainerKind.array) {
          throw const JsonStreamFormatException(
            '"omissions" must be an array.',
          );
        }
      },
    )) {
      if (event.keys.isEmpty || event.keys.first != 'omissions') continue;
      if (event.value is! String) {
        throw const JsonStreamFormatException(
          'Every omission entry must be a string.',
        );
      }
      if (++count > 64) {
        throw const JsonStreamFormatException(
          'Too many omission entries in store.json.',
        );
      }
      hasOmissions = true;
    }
    return hasOmissions;
  }

  Future<void> _validateOmissions(SectionJsonInput input) async {
    var count = 0;
    await for (final event in input.valuesAtDepth(2)) {
      if (event.keys.isEmpty || event.keys.first != 'omissions') continue;
      if (event.value is! String) {
        throw const JsonStreamFormatException(
          'Every omission entry must be a string.',
        );
      }
      if (++count > 64) {
        throw const JsonStreamFormatException(
          'Too many omission entries in store.json.',
        );
      }
    }
  }

  Future<List<PluginStorageOwnershipRecord>> _validateOwnershipMetadata(
    SectionJsonInput input,
  ) async {
    final ownership = _ownership;
    if (ownership == null) return const [];
    final claims = <PluginStorageOwnershipRecord>[];
    var count = 0;
    await for (final event in input.valuesAtDepth(2)) {
      if (event.keys.isEmpty || event.keys.first != 'ownership') {
        continue;
      }
      final value = event.value;
      if (value is! Map ||
          value.length != 2 ||
          value['pluginId'] is! String ||
          value['namespace'] is! String) {
        throw const InvalidPluginStorageOwnershipClaims();
      }
      if (++count > 256) {
        throw const InvalidPluginStorageOwnershipClaims();
      }
      try {
        claims.add(
          ownership.validateExplicit(
            pluginId: value['pluginId'] as String,
            namespace: value['namespace'] as String,
          ),
        );
      } on FormatException {
        throw const InvalidPluginStorageOwnershipClaims();
      }
    }
    try {
      ownership.validateClaims(claims);
    } on FormatException {
      throw const InvalidPluginStorageOwnershipClaims();
    }
    return claims;
  }

  Future<Set<String>> ownedStorageIds(SectionJsonInput input) async {
    final namespaces = await validateJson(input);
    final claims = await _validateOwnershipMetadata(input);
    return {
      ...claims.map((claim) => claim.pluginId),
      for (final namespace in namespaces)
        if (_isProtected(namespace) || _pendingOwner(namespace, claims) != null)
          ?_ownerForNamespace(namespace, claims),
    };
  }

  Future<bool> hasOwnedStorage(SectionJsonInput input) async =>
      (await ownedStorageIds(input)).isNotEmpty;

  bool _sameOwnershipSnapshot(
    Iterable<PluginStorageOwnershipRecord> first,
    Iterable<PluginStorageOwnershipRecord> second,
  ) {
    String key(PluginStorageOwnershipRecord record) =>
        '${record.namespace.toLowerCase()}\u0000${record.pluginId}';
    final firstKeys = {for (final record in first) key(record)};
    final secondKeys = {for (final record in second) key(record)};
    return firstKeys.length == secondKeys.length &&
        firstKeys.containsAll(secondKeys);
  }

  PluginStorageOwnershipRecord? _ownerRecordForNamespace(
    String namespace,
    Iterable<PluginStorageOwnershipRecord> claims,
  ) {
    final scoped = Zone.current[kvStoreOwnershipSnapshotZoneKey];
    final snapshot = scoped is List<PluginStorageOwnershipRecord>
        ? scoped
        : null;
    PluginStorageOwnershipRecord? ownerFor(String identity) {
      if (snapshot != null) {
        for (final record in snapshot) {
          if (record.namespace == identity) return record;
        }
        return null;
      }
      return _ownership?.recordForCanonicalNamespace(identity);
    }

    final rawIdentity = namespace.toLowerCase();
    final rawOwner = ownerFor(rawIdentity);
    if (rawOwner != null &&
        !(rawIdentity == 'default' && rawOwner.pluginId == 'default')) {
      return rawOwner;
    }
    if (snapshot == null) {
      for (final claim in claims) {
        if (claim.namespace == rawIdentity &&
            !(rawIdentity == 'default' && claim.pluginId == 'default')) {
          return claim;
        }
      }
    }
    final restIdentity = _store.namespaceIdentity(namespace).toLowerCase();
    if (restIdentity == _store.namespaceIdentity('default').toLowerCase()) {
      return null;
    }
    final identityStore = _pluginStore ?? _store;
    final identity = identityStore.namespaceIdentity(namespace).toLowerCase();
    final owner = ownerFor(identity);
    if (owner != null) return owner;
    if (snapshot == null) {
      for (final claim in claims) {
        if (claim.namespace == identity) return claim;
      }
    }
    return null;
  }

  String? _ownerForNamespace(
    String namespace,
    Iterable<PluginStorageOwnershipRecord> claims,
  ) => _ownerRecordForNamespace(namespace, claims)?.pluginId;

  String _namespaceArgumentForNamespace(
    String namespace,
    Iterable<PluginStorageOwnershipRecord> claims,
  ) {
    final owner = _ownerRecordForNamespace(namespace, claims);
    if (owner == null) return namespace;
    final store = _pluginStore ?? _store;
    return store is HiveStoreService ? owner.pluginId : owner.namespace;
  }

  bool _isProtected(String namespace) =>
      _ownerForNamespace(namespace, const []) != null;

  String? _pendingOwner(
    String namespace,
    Iterable<PluginStorageOwnershipRecord> claims,
  ) => _ownerRecordForNamespace(namespace, claims)?.pluginId;

  bool _isSecureNamespace(String identity) => const {
    'secure',
    'credentials',
    'credentialstore',
    'securecredentials',
    'secure_credentials',
  }.contains(identity.toLowerCase());
}
