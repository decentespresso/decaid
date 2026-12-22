part of '../webserver_service.dart';

class WebUIHandler {
  final WebUIStorage _storage;
  final WebUIService _service;

  WebUIHandler({required this._storage, required this._service});

  ({String? id, Response? error}) _adoptInstallationId(
    Map<String, dynamic> body,
  ) {
    if (!body.containsKey('adoptInstallationId') ||
        body['adoptInstallationId'] == null) {
      return (id: null, error: null);
    }
    final raw = body['adoptInstallationId'];
    if (raw is! String || !isManagedSkinIdentifier(raw)) {
      return (
        id: null,
        error: jsonBadRequest({'error': 'Invalid adoptInstallationId'}),
      );
    }
    return (id: raw, error: null);
  }

  String _redactedUrlForLog(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme) return value;
    if (uri.scheme != 'http' && uri.scheme != 'https') return value;
    final authority = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    final path = uri.path;
    final suffix = uri.hasQuery || uri.hasFragment ? '?...' : '';
    return '${uri.scheme}://$authority$path$suffix';
  }

  Object _redactedErrorForLog(Object error, String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || (!uri.hasQuery && !uri.hasFragment)) return error;
    var text = error.toString();
    var changed = false;
    if (text.contains(url)) {
      text = text.replaceAll(url, _redactedUrlForLog(url));
      changed = true;
    }
    if (uri.query.isNotEmpty && text.contains(uri.query)) {
      text = text.replaceAll(uri.query, '<redacted>');
      changed = true;
    }
    if (uri.fragment.isNotEmpty && text.contains(uri.fragment)) {
      text = text.replaceAll(uri.fragment, '<redacted>');
      changed = true;
    }
    return changed ? text : error;
  }

  void addRoutes(RouterPlus app) {
    app.get('/api/v1/webui/skins', _handleListSkins);

    app.get('/api/v1/webui/skins/default', _handleGetDefaultSkin);

    app.put('/api/v1/webui/skins/default', _handleSetDefaultSkin);

    app.get('/api/v1/webui/skins/<id>', _handleGetSkin);

    app.post(
      '/api/v1/webui/skins/install/github-release',
      _handleInstallFromGitHubRelease,
    );

    app.post(
      '/api/v1/webui/skins/install/github-branch',
      _handleInstallFromGitHubBranch,
    );

    app.post('/api/v1/webui/skins/install/url', _handleInstallFromUrl);

    app.delete('/api/v1/webui/skins/<id>', _handleRemoveSkin);

    app.post('/api/v1/webui/skins/update', _handleUpdateSkins);

    app.get('/api/v1/webui/server/status', _handleServerStatus);
    app.post('/api/v1/webui/server/start', _handleServerStart);
    app.post('/api/v1/webui/server/stop', _handleServerStop);

    app.get('/api/v1/webui/skin-assets/<id>/<path|.*>', _handleGetSkinAssets);
  }

  Future<Response> _handleListSkins(Request request) async {
    try {
      final skins = _storage.installedSkins;
      return jsonOk(skins.map((skin) => skin.toJson()).toList());
    } catch (e, st) {
      log.severe('Failed to list skins', e, st);
      return jsonError({'error': e.toString()});
    }
  }

  Future<Response> _handleGetSkin(Request request, String id) async {
    try {
      final skin = _storage.getSkin(id);
      if (skin == null) {
        return jsonNotFound({'error': 'Skin not found: $id'});
      }
      return jsonOk(skin.toJson());
    } catch (e, st) {
      log.severe('Failed to get skin: $id', e, st);
      return jsonError({'error': e.toString()});
    }
  }

  Future<Response> _handleGetDefaultSkin(Request request) async {
    try {
      final defaultSkin = _storage.defaultSkin;
      if (defaultSkin == null) {
        return jsonNotFound({'error': 'No default skin available'});
      }
      return jsonOk(defaultSkin.toJson());
    } catch (e, st) {
      log.severe('Failed to get default skin', e, st);
      return jsonError({'error': e.toString()});
    }
  }

  Future<Response> _handleSetDefaultSkin(Request request) async {
    try {
      final body = jsonDecode(
        await readBoundedRequestBodyString(
          request,
          maxBytes: smallRequestBodyBytes,
          timeout: smallRequestBodyTimeout,
        ),
      ) as Map<String, dynamic>;
      final skinId = body['skinId'] as String?;

      if (skinId == null || skinId.isEmpty) {
        return jsonBadRequest({'error': 'Missing required field: skinId'});
      }

      log.info('Setting default skin to: $skinId');
      await _storage.setDefaultSkin(skinId);

      return jsonOk({
        'success': true,
        'message': 'Default skin updated successfully',
        'skinId': skinId,
      });
    } on RequestBodyReadException {
      rethrow;
    } catch (e, st) {
      log.severe('Failed to set default skin', e, st);
      if (e.toString().contains('Skin not found')) {
        return jsonNotFound({'error': e.toString()});
      }
      return jsonError({'error': e.toString()});
    }
  }

  Future<Response> _handleInstallFromGitHubRelease(Request request) async {
    try {
      final body = jsonDecode(
        await readBoundedRequestBodyString(
          request,
          maxBytes: smallRequestBodyBytes,
          timeout: smallRequestBodyTimeout,
        ),
      ) as Map<String, dynamic>;
      final repo = body['repo'] as String?;

      if (repo == null || repo.isEmpty) {
        return jsonBadRequest({'error': 'Missing required field: repo'});
      }

      final asset = body['asset'] as String?;
      final prerelease = body['prerelease'] as bool? ?? false;
      final adopt = _adoptInstallationId(body);
      if (adopt.error != null) return adopt.error!;

      log.info('Installing skin from GitHub release: $repo');

      final installed = await _storage.installFromGitHubRelease(
        repo,
        assetName: asset,
        includePrerelease: prerelease,
        adoptInstallationId: adopt.id,
      );

      return jsonOk({
        'success': true,
        'message': 'Skin installed successfully from GitHub release',
        'repo': repo,
        'id': installed.id,
        'manifestId': installed.manifestId,
      });
    } on RequestBodyReadException {
      rethrow;
    } catch (e, st) {
      log.severe('Failed to install skin from GitHub release', e, st);
      return jsonError({
        'error': remoteErrorMessage(e, action: 'install the skin'),
      });
    }
  }

  Future<Response> _handleInstallFromGitHubBranch(Request request) async {
    try {
      final body = jsonDecode(
        await readBoundedRequestBodyString(
          request,
          maxBytes: smallRequestBodyBytes,
          timeout: smallRequestBodyTimeout,
        ),
      ) as Map<String, dynamic>;
      final repo = body['repo'] as String?;

      if (repo == null || repo.isEmpty) {
        return jsonBadRequest({'error': 'Missing required field: repo'});
      }

      final branch = body['branch'] as String? ?? 'main';
      final adopt = _adoptInstallationId(body);
      if (adopt.error != null) return adopt.error!;

      log.info('Installing skin from GitHub branch: $repo/$branch');

      final installed = await _storage.installFromGitHub(
        repo,
        branch: branch,
        adoptInstallationId: adopt.id,
      );

      return jsonOk({
        'success': true,
        'message': 'Skin installed successfully from GitHub branch',
        'repo': repo,
        'branch': branch,
        'id': installed.id,
        'manifestId': installed.manifestId,
      });
    } on RequestBodyReadException {
      rethrow;
    } catch (e, st) {
      log.severe('Failed to install skin from GitHub branch', e, st);
      return jsonError({
        'error': remoteErrorMessage(e, action: 'install the skin'),
      });
    }
  }

  Future<Response> _handleInstallFromUrl(Request request) async {
    String? url;
    try {
      final body = jsonDecode(
        await readBoundedRequestBodyString(
          request,
          maxBytes: smallRequestBodyBytes,
          timeout: smallRequestBodyTimeout,
        ),
      ) as Map<String, dynamic>;
      url = body['url'] as String?;

      if (url == null || url.isEmpty) {
        return jsonBadRequest({'error': 'Missing required field: url'});
      }
      final adopt = _adoptInstallationId(body);
      if (adopt.error != null) return adopt.error!;

      log.info('Installing skin from URL: ${_redactedUrlForLog(url)}');

      final installed = await _storage.installFromUrl(
        url,
        adoptInstallationId: adopt.id,
      );

      return jsonOk({
        'success': true,
        'message': 'Skin installed successfully from URL',
        'url': url,
        'id': installed.id,
        'manifestId': installed.manifestId,
      });
    } on RequestBodyReadException {
      rethrow;
    } catch (e, st) {
      final requestUrl = url;
      log.severe(
        'Failed to install skin from URL'
        '${requestUrl == null ? '' : ': ${_redactedUrlForLog(requestUrl)}'}',
        requestUrl == null ? e : _redactedErrorForLog(e, requestUrl),
        st,
      );
      return jsonError({
        'error': remoteErrorMessage(e, action: 'install the skin'),
      });
    }
  }

  Future<Response> _handleRemoveSkin(Request request, String id) async {
    try {
      log.info('Removing skin: $id');

      await _storage.removeSkin(id);

      return jsonOk({
        'success': true,
        'message': 'Skin removed successfully',
        'id': id,
      });
    } catch (e, st) {
      log.severe('Failed to remove skin: $id', e, st);
      if (e.toString().contains('Cannot remove bundled skin')) {
        return jsonForbidden({'error': e.toString()});
      }
      if (e.toString().contains('Skin not found')) {
        return jsonNotFound({'error': e.toString()});
      }
      return jsonError({'error': e.toString()});
    }
  }

  Future<Response> _handleUpdateSkins(Request request) async {
    try {
      final report = await _storage.checkForSkinUpdates();
      return jsonOk({
        'message': 'Skin update check completed',
        'results': report.results.map((r) => r.toJson()).toList(),
      });
    } catch (e, st) {
      log.warning('Skin update check failed', e, st);
      return jsonError({
        'error': remoteErrorMessage(e, action: 'check for skin updates'),
      });
    }
  }

  Response _handleServerStatus(Request request) {
    return jsonOk({
      'serving': _service.isServing,
      'path': _service.isServing ? _service.serverPath() : null,
      'port': _service.isServing ? _service.port : null,
      'ip': _service.isServing ? _service.serverIP() : null,
    });
  }

  Future<Response> _handleServerStart(Request request) async {
    if (_service.isServing) {
      return jsonOk({'message': 'Already serving'});
    }
    final defaultSkin = _storage.defaultSkin;
    if (defaultSkin == null) {
      return jsonBadRequest({
        'error': 'No default skin set. Set defaultSkinId in settings first.',
      });
    }
    try {
      await _service.serveFolderAtPath(defaultSkin.path);
      return jsonOk({
        'message': 'WebUI server started',
        'path': defaultSkin.path,
      });
    } catch (e) {
      return jsonError({'error': 'Failed to start: $e'});
    }
  }

  Future<Response> _handleServerStop(Request request) async {
    if (!_service.isServing) {
      return jsonOk({'message': 'Not serving'});
    }
    try {
      await _service.stopServing();
      return jsonOk({'message': 'WebUI server stopped'});
    } catch (e) {
      return jsonError({'error': 'Failed to stop: $e'});
    }
  }

  Future<Response> _handleGetSkinAssets(
    Request request,
    String id,
    String filepath,
  ) async {
    log.fine("serving $filepath for $id");

    if (!_storage.isSkinInstalled(id)) {
      return jsonNotFound({'error': 'Skin not found: $id'});
    }

    final base = p.normalize(p.absolute(_storage.getSkinPath(id)));
    final target = p.normalize(p.absolute(p.join(base, filepath)));
    if (target != base && !p.isWithin(base, target)) {
      log.warning('rejected skin-asset path traversal: $id -> $filepath');
      return jsonForbidden({'error': 'Invalid asset path'});
    }
    if (isReservedSkinHostMarkerPath(filepath) ||
        isReservedSkinHostMarkerPath(target)) {
      return jsonNotFound({'error': 'Asset not found'});
    }

    final resource = File(target);
    if (!await resource.exists()) {
      return jsonNotFound({'error': 'Asset not found'});
    }

    try {
      final content = await resource.readAsBytes();
      final headerBytes = content.length < 32
          ? content
          : content.sublist(0, 32);
      final type = lookupMimeType(resource.path, headerBytes: headerBytes);
      return Response.ok(
        content,
        headers: {'content-type': type ?? 'application/octet-stream'},
      );
    } catch (e, st) {
      log.warning('unable to serve requested skin asset', e, st);
      return jsonError({'exception': e.toString()});
    }
  }
}
