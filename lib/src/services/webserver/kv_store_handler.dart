part of '../webserver_service.dart';

final class KvStoreHandler {
  KvStoreHandler({
    required this.coordinator,
    KeyValueStoreService? store,
    this.ownership,
  }) : store = store ?? HiveStoreService(defaultNamespace: "kvStore");

  final StorageOperationCoordinator coordinator;
  final KeyValueStoreService store;
  final PluginStorageOwnershipRegistry? ownership;

  Future<Response?> _authorizeNamespace(
    Request request,
    String namespace,
  ) async {
    final ownership = this.ownership;
    if (ownership != null && !ownership.isReady) {
      return jsonServiceUnavailable({
        'error': 'plugin_storage_ownership_unavailable',
      });
    }
    final identity = store.namespaceIdentity(namespace);
    if (ownership?.ownerForCanonicalNamespace(identity) == null) return null;
    return requireLiveExtensionManagement(
      request,
      action: '${request.method} /api/v1/store plugin storage',
    );
  }

  Future<void> _revalidateNamespace(Request request, String namespace) async {
    final refusal = await _authorizeNamespace(request, namespace);
    if (refusal != null) {
      throw StorageOperationDispatchException(refusal);
    }
  }

  Future<Response> _coordinatedRead(
    Request request,
    String namespace,
    String? key,
    Future<Object?> Function() backend,
    Response Function(Object? value) respond,
  ) => _coordinated(() async {
    final identity = store.namespaceIdentity(namespace);
    final value = await coordinator.read(
      identity,
      key,
      backend,
      beforeDispatch: () => _revalidateNamespace(request, namespace),
    );
    try {
      return respond(value);
    } on JsonUnsupportedObjectError {
      throw const StorageOperationException(StorageErrorCode.storageError);
    }
  });

  Future<Response> _coordinatedWrite(
    Request request,
    String namespace,
    String key,
    Future<void> Function() backend,
  ) => _coordinated(() async {
    await coordinator.write(
      store.namespaceIdentity(namespace),
      key,
      backend,
      beforeDispatch: () => _revalidateNamespace(request, namespace),
    );
    return jsonOk({});
  });

  Future<Response> _coordinated(Future<Response> Function() operation) async {
    try {
      return await operation();
    } on StorageOperationDispatchException catch (e) {
      return e.response as Response;
    } on StorageOperationException catch (e) {
      final body = {'error': e.code.wireName, 'message': e.code.message};
      return switch (e.code) {
        StorageErrorCode.invalidKey => jsonBadRequest(body),
        StorageErrorCode.storageError => jsonError(body),
        StorageErrorCode.timeout ||
        StorageErrorCode.writeIndeterminate => jsonGatewayTimeout(body),
        _ => jsonServiceUnavailable(body),
      };
    }
  }

  void addRoutes(RouterPlus app) {
    app.get('/api/v1/store/<namespace>', (Request req) async {
      final namespace = req.params['namespace'];
      if (namespace == null) {
        return jsonBadRequest({'error': 'Missing namespace'});
      }
      final refusal = await _authorizeNamespace(req, namespace);
      if (refusal != null) return refusal;
      if (req.url.queryParameters['full'] == '1') {
        return _coordinatedRead(
          req,
          namespace,
          null,
          () => store.getAll(namespace: namespace),
          (all) => jsonOkConditional(req, all),
        );
      }
      return _coordinatedRead(
        req,
        namespace,
        null,
        () => store.keys(namespace: namespace),
        jsonOk,
      );
    });

    app.get('/api/v1/store/<namespace>/<key>', (Request req) async {
      final namespace = req.params['namespace'];
      final key = req.params['key'];
      if (namespace == null || key == null) {
        return jsonBadRequest({'error': 'Missing namespace or key'});
      }
      final refusal = await _authorizeNamespace(req, namespace);
      if (refusal != null) return refusal;
      return _coordinatedRead(
        req,
        namespace,
        key,
        () => store.get(namespace: namespace, key: key),
        jsonOk,
      );
    });

    app.delete('/api/v1/store/<namespace>/<key>', (Request req) async {
      final namespace = req.params['namespace'];
      final key = req.params['key'];
      if (namespace == null || key == null) {
        return jsonBadRequest({'error': 'Missing namespace or key'});
      }
      final refusal = await _authorizeNamespace(req, namespace);
      if (refusal != null) return refusal;
      return _coordinatedWrite(
        req,
        namespace,
        key,
        () => store.delete(key: key, namespace: namespace),
      );
    });

    app.post('/api/v1/store/<namespace>/<key>', (Request req) async {
      final namespace = req.params['namespace'];
      final key = req.params['key'];
      final value = await readBoundedRequestBodyString(
        req,
        maxBytes: largeRequestBodyBytes,
        timeout: largeRequestBodyTimeout,
      );
      final maybeJson = jsonDecode(value);
      if (namespace == null || key == null) {
        return jsonBadRequest({'error': 'Missing namespace or key'});
      }
      final refusal = await _authorizeNamespace(req, namespace);
      if (refusal != null) return refusal;
      return _coordinatedWrite(
        req,
        namespace,
        key,
        () => store.set(
          key: key,
          value: maybeJson ?? value,
          namespace: namespace,
        ),
      );
    });
  }
}
