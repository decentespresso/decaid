import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_result.dart';
import 'package:reaprime/src/services/webserver/data_export_handler.dart';
import 'package:reaprime/src/services/webserver/bounded_request_body.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver/json_response.dart';
import 'package:reaprime/src/util/temp_archive_files.dart';
import 'package:shelf_plus/shelf_plus.dart';

enum SyncMode { pull, push, twoWay }

class SyncTargetException implements Exception {
  final String error;
  final String message;
  final int? statusCode;

  const SyncTargetException(this.error, this.message, {this.statusCode});

  @override
  String toString() => 'SyncTargetException: $message';
}

class _LocalExportException implements Exception {
  final Object cause;

  const _LocalExportException(this.cause);
}

class DataSyncHandler {
  static const _skippedPushMessage =
      'Push was not attempted because pull did not complete.';
  static const _settingsSection = 'settings';

  final DataExportHandler _exportHandler;
  final http.Client _httpClient;
  final Logger _log = Logger('DataSyncHandler');

  DataSyncHandler({required this._exportHandler, required this._httpClient});

  void addRoutes(RouterPlus app) {
    app.post('/api/v1/data/sync', _handleSync);
  }

  Future<Response> _handleSync(Request request) async {
    final dynamic decoded;
    try {
      final limits = _exportHandler.limits;
      final body = await readBoundedRequestBodyString(
        request,
        maxBytes: limits.maxSyncRequestBytes,
        timeout: limits.syncIdleTimeout,
      );
      decoded = jsonDecode(body);
    } on RequestBodyReadException catch (error) {
      return error.statusCode == 413
          ? jsonPayloadTooLarge({
              'error': 'Request body too large',
              'message': 'The sync request body exceeds the size limit.',
            })
          : jsonRequestTimeout({
              'error': 'Request body timed out',
              'message': 'The sync request body was not received in time.',
            });
    } catch (_) {
      return jsonBadRequest({'error': 'Invalid JSON'});
    }
    if (decoded is! Map) {
      return jsonBadRequest({
        'error': 'Invalid JSON',
        'message': 'The request body must be a JSON object.',
      });
    }
    final body = Map<String, dynamic>.from(decoded);

    final target = body['target'];
    if (target is! String || target.isEmpty) {
      return jsonBadRequest({
        'error': 'Missing required field',
        'message': '"target" is required',
      });
    }
    final targetUri = _parseTarget(target);
    if (targetUri == null) {
      return jsonBadRequest({
        'error': 'Invalid target URL',
        'message':
            '"target" must be an HTTP/HTTPS origin without a path, '
            'query, or fragment (e.g., http://192.168.1.50:8080)',
      });
    }

    final modeValue = body['mode'];
    if (modeValue is! String) {
      return jsonBadRequest({
        'error': 'Missing required field',
        'message': '"mode" is required. Valid values: pull, push, two_way',
      });
    }
    final mode = _parseMode(modeValue);
    if (mode == null) {
      return jsonBadRequest({
        'error': 'Invalid mode',
        'message': 'Valid values: pull, push, two_way',
      });
    }

    final onConflict = body['onConflict'];
    if (onConflict != null && onConflict is! String) {
      return jsonBadRequest({
        'error': 'Invalid onConflict value',
        'message': 'Valid values: skip, overwrite',
      });
    }
    final strategy = _parseStrategy(onConflict as String? ?? 'skip');
    if (strategy == null) {
      return jsonBadRequest({
        'error': 'Invalid onConflict value',
        'message': 'Valid values: skip, overwrite',
      });
    }

    final continueValue = body['continueOnPullFailure'];
    if (continueValue != null && continueValue is! bool) {
      return jsonBadRequest({
        'error': 'Invalid continueOnPullFailure value',
        'message': 'continueOnPullFailure must be a boolean',
      });
    }
    final continueOnPullFailure = continueValue as bool? ?? false;
    if (continueOnPullFailure && mode != SyncMode.twoWay) {
      return jsonBadRequest({
        'error': 'Invalid continueOnPullFailure value',
        'message': 'continueOnPullFailure applies only to two_way mode',
      });
    }

    final sectionsResult = _parseSections(body['sections']);
    if (sectionsResult.error != null) {
      return jsonBadRequest(sectionsResult.error!);
    }
    final sections = sectionsResult.sections;
    final expectedSections = sections ?? _exportHandler.sectionKeys;

    final pullsSettings =
        (mode == SyncMode.pull || mode == SyncMode.twoWay) &&
        (sections == null || sections.contains(_settingsSection));
    if (pullsSettings) {
      final originRefusal = requireTrustedBrowserOrigin(
        request,
        action: 'POST /api/v1/data/sync settings pull',
      );
      if (originRefusal != null) return originRefusal;
    }

    final authorizationRevalidator =
        request.context[extensionManagementRevalidatorContextKey]
            is ExtensionManagementRevalidator
        ? (request.context[extensionManagementRevalidatorContextKey]
              as ExtensionManagementRevalidator)
        : null;
    final extensionsAuthorized = authorizationRevalidator != null;
    DataTransferPhaseOutcome? pull;
    DataTransferPhaseOutcome? push;

    if (mode == SyncMode.pull || mode == SyncMode.twoWay) {
      try {
        pull = await _pull(
          targetUri,
          strategy,
          expectedSections,
          extensionsAuthorized: extensionsAuthorized,
          authorizationRevalidator: authorizationRevalidator?.current,
        );
      } catch (error) {
        pull = _failure(error);
      }
    }

    if (mode == SyncMode.push) {
      try {
        push = await _push(
          targetUri,
          strategy,
          sections,
          expectedSections,
          extensionsAuthorized: extensionsAuthorized,
          authorizationRevalidator: authorizationRevalidator?.current,
        );
      } catch (error) {
        push = _failure(error);
      }
    } else if (mode == SyncMode.twoWay) {
      if (pull!.complete || (continueOnPullFailure && !pull.pending)) {
        try {
          push = await _push(
            targetUri,
            strategy,
            sections,
            expectedSections,
            extensionsAuthorized: extensionsAuthorized,
            authorizationRevalidator: authorizationRevalidator?.current,
          );
        } catch (error) {
          push = _failure(error);
        }
      } else {
        push = DataTransferPhaseOutcome(
          status: DataTransferStatus.skipped,
          sections: {},
          reason: 'pull_not_complete',
          message: _skippedPushMessage,
        );
      }
    }

    return _response(mode: mode, pull: pull, push: push);
  }

  Future<DataTransferPhaseOutcome> _pull(
    Uri targetUri,
    ConflictStrategy strategy,
    List<String> expectedSections, {
    required bool extensionsAuthorized,
    Future<bool> Function()? authorizationRevalidator,
  }) async {
    final limits = _exportHandler.limits;
    _log.info('Pulling data from $targetUri');
    final tempDir = await TempArchiveDir.create('reaprime-sync-pull-');
    final deadline = DateTime.now().add(limits.syncOverallTimeout);
    final abortCompleter = Completer<void>();
    final abortTimer = Timer(limits.syncOverallTimeout, () {
      if (!abortCompleter.isCompleted) abortCompleter.complete();
    });
    try {
      final request = http.AbortableRequest(
        'GET',
        targetUri.resolve('/api/v1/data/export'),
        abortTrigger: abortCompleter.future,
      );
      final streamed = await _httpClient
          .send(request)
          .timeout(_remaining(deadline));

      if (streamed.statusCode != 200 && streamed.statusCode != 202) {
        throw SyncTargetException(
          'Target error',
          'Target returned status ${streamed.statusCode}',
          statusCode: streamed.statusCode,
        );
      }

      final zipFile = File(tempDir.filePath('pull.zip'));
      final raf = await zipFile.open(mode: FileMode.write);
      var received = 0;
      Object? abortError;
      final done = Completer<void>();
      StreamSubscription<List<int>>? sub;
      try {
        sub = streamed.stream
            .timeout(limits.syncIdleTimeout)
            .listen(
              (chunk) {
                if (abortError != null) return;
                received += chunk.length;
                if (received > limits.maxImportRequestBytes) {
                  abortError = InvalidBackupException(
                    message: 'The pulled archive exceeds the size limit.',
                    reason: 'request_too_large',
                  );
                  sub?.cancel();
                  done.completeError(abortError!);
                  return;
                }
                raf.writeFromSync(chunk);
              },
              onError: (Object e, StackTrace st) {
                if (abortError == null) done.completeError(e, st);
              },
              onDone: () {
                if (abortError != null) {
                  done.completeError(abortError!);
                } else {
                  done.complete();
                }
              },
              cancelOnError: true,
            );
        await done.future.timeout(_remaining(deadline));
      } finally {
        abortTimer.cancel();
        await sub?.cancel();
        await raf.close();
      }

      final legacyOutcome = await _readLegacyPullOutcome(
        zipFile,
        expectedSections,
        statusCode: streamed.statusCode,
      );
      if (legacyOutcome != null) return legacyOutcome;

      final outcome = await _exportHandler.importFromZipFile(
        zipFile,
        strategy,
        sections: expectedSections,
        extensionsAuthorized: extensionsAuthorized,
        authorizationRevalidator: authorizationRevalidator,
      );
      return outcome.phase;
    } finally {
      await tempDir.dispose();
    }
  }

  Future<DataTransferPhaseOutcome?> _readLegacyPullOutcome(
    File responseFile,
    List<String> expectedSections, {
    required int statusCode,
  }) async {
    final length = await responseFile.length();
    if (length == 0 || length > _exportHandler.limits.maxSyncResponseBytes) {
      return null;
    }
    final bytes = await responseFile.readAsBytes();
    final first = bytes.firstWhere((byte) => byte > 0x20, orElse: () => 0);
    if (first != 0x7B) return null;

    dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final map = Map<String, dynamic>.from(decoded);
    if (!map.containsKey('status') &&
        !map.containsKey('sections') &&
        !map.containsKey('complete') &&
        !map.containsKey('partial')) {
      return null;
    }
    return DataTransferPhaseOutcome.fromRemote(
      map,
      expectedSections,
      statusCode: statusCode,
    );
  }

  Future<DataTransferPhaseOutcome> _push(
    Uri targetUri,
    ConflictStrategy strategy,
    List<String>? sections,
    List<String> expectedSections, {
    required bool extensionsAuthorized,
    Future<bool> Function()? authorizationRevalidator,
  }) async {
    final limits = _exportHandler.limits;
    _log.info('Pushing data to $targetUri');
    final tempDir = await TempArchiveDir.create('reaprime-sync-push-');
    try {
      final localOmissions = <String>{};
      final DataExportArchive archive;
      try {
        archive = await _exportHandler.exportToZipArchive(
          tempDir.directory,
          sections: sections,
          extensionsAuthorized: extensionsAuthorized,
          authorizationRevalidator: authorizationRevalidator,
          omissionSink: localOmissions.add,
        );
      } catch (error) {
        throw _LocalExportException(error);
      }

      final length = await archive.file.length();
      final deadline = DateTime.now().add(limits.syncOverallTimeout);
      final abortCompleter = Completer<void>();
      final request = http.AbortableStreamedRequest(
        'POST',
        targetUri
            .resolve('/api/v1/data/import')
            .replace(queryParameters: {'onConflict': strategy.name}),
        abortTrigger: abortCompleter.future,
      );
      request.headers['content-type'] = 'application/octet-stream';
      request.contentLength = length;

      var bodySent = false;
      var aborted = false;
      Stream<List<int>> bodyStream() async* {
        await for (final chunk in archive.file.openRead()) {
          yield chunk;
        }
        bodySent = true;
      }

      try {
        await archive.verifyReadyForDelivery();
      } catch (error) {
        throw _LocalExportException(error);
      }
      final bodyStreamDone = request.sink.addStream(bodyStream()).then((
        _,
      ) async {
        if (!aborted) await request.sink.close();
      });

      Future<void> abortUpload() async {
        aborted = true;
        if (!abortCompleter.isCompleted) abortCompleter.complete();
        try {
          await bodyStreamDone;
        } catch (_) {}
      }

      try {
        final completed = await Future.wait<Object?>([
          _httpClient.send(request),
          bodyStreamDone,
        ], eagerError: true).timeout(_remaining(deadline));
        final streamed = completed.first as http.StreamedResponse;
        final statusCode = streamed.statusCode;
        if (statusCode != 200 && statusCode != 202 && statusCode != 207) {
          throw SyncTargetException(
            'Target error',
            'Target returned status $statusCode',
            statusCode: statusCode,
          );
        }

        final body = await _readBoundedResponse(
          streamed.stream,
          limits.maxSyncResponseBytes,
          limits.syncIdleTimeout,
          _remaining(deadline),
        );

        final dynamic decoded;
        try {
          decoded = jsonDecode(body);
        } catch (_) {
          return DataTransferPhaseOutcome.failed(
            error: 'Invalid target response',
            message: 'The target returned invalid JSON.',
            reason: 'invalid_json',
          );
        }
        if (statusCode == 202) {
          return DataTransferPhaseOutcome(
            status: DataTransferStatus.pending,
            sections: const {},
            error: 'Target pending',
            message: 'The target has not completed the import.',
            reason: 'pending',
            statusCode: statusCode,
          );
        }
        final remoteOutcome = DataTransferPhaseOutcome.fromRemote(
          decoded,
          expectedSections,
          minimumStatus: statusCode == 207 ? DataTransferStatus.partial : null,
        );
        if (localOmissions.isEmpty ||
            (remoteOutcome.status != DataTransferStatus.complete &&
                remoteOutcome.status != DataTransferStatus.partial)) {
          return remoteOutcome;
        }
        return DataTransferPhaseOutcome(
          status: DataTransferStatus.partial,
          sections: remoteOutcome.sections,
          error: remoteOutcome.error,
          message:
              remoteOutcome.message ?? 'The local export omitted some data.',
          reason: 'local_omission',
          statusCode: remoteOutcome.statusCode,
          pendingImportId: remoteOutcome.pendingImportId,
        );
      } on TimeoutException {
        final uploadComplete = bodySent;
        await abortUpload();
        if (uploadComplete) {
          return DataTransferPhaseOutcome.failed(
            error: 'Sync timed out',
            message:
                'The sync timed out; the target may have already '
                'imported the pushed archive.',
            reason: 'timeout_unknown',
          );
        }
        rethrow;
      } catch (_) {
        await abortUpload();
        rethrow;
      }
    } finally {
      await tempDir.dispose();
    }
  }

  Duration _remaining(DateTime deadline) {
    final left = deadline.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  Response _response({
    required SyncMode mode,
    required DataTransferPhaseOutcome? pull,
    required DataTransferPhaseOutcome? push,
  }) {
    final phases = [pull, push].whereType<DataTransferPhaseOutcome>().toList();
    final status = _operationStatus(mode, phases);
    final result = <String, dynamic>{
      'status': status.name,
      'complete': status == DataTransferStatus.complete,
      'partial': status == DataTransferStatus.partial,
      'mode': _wireMode(mode),
      if (pull != null) 'pull': _legacyPhaseResult(pull),
      if (push != null) 'push': _legacyPhaseResult(push),
      'phases': {
        if (pull != null) 'pull': pull.toMetadata(),
        if (push != null) 'push': push.toMetadata(),
      },
    };

    if (status == DataTransferStatus.complete) return jsonOk(result);
    if (status == DataTransferStatus.pending) {
      return Response(
        202,
        body: jsonEncode(result),
        headers: {'content-type': 'application/json'},
      );
    }
    if (mode == SyncMode.twoWay && status == DataTransferStatus.partial) {
      return jsonMultiStatus(result);
    }
    return jsonBadGateway(result);
  }

  Map<String, dynamic> _legacyPhaseResult(DataTransferPhaseOutcome phase) {
    if (phase.status == DataTransferStatus.skipped) return {};
    if (phase.sections.isNotEmpty) return phase.sectionResults;
    final result = phase.toMetadata();
    if (phase.statusCode != null) result['status'] = phase.statusCode;
    return result;
  }

  DataTransferStatus _operationStatus(
    SyncMode mode,
    List<DataTransferPhaseOutcome> phases,
  ) {
    if (phases.every((phase) => phase.complete)) {
      return DataTransferStatus.complete;
    }
    if (phases.any((phase) => phase.pending)) {
      return DataTransferStatus.pending;
    }
    if (mode == SyncMode.twoWay &&
        phases.any(
          (phase) =>
              phase.status == DataTransferStatus.complete ||
              phase.status == DataTransferStatus.partial,
        )) {
      return DataTransferStatus.partial;
    }
    if (mode != SyncMode.twoWay &&
        phases.any((phase) => phase.status == DataTransferStatus.partial)) {
      return DataTransferStatus.partial;
    }
    return DataTransferStatus.failed;
  }

  DataTransferPhaseOutcome _failure(Object error) {
    if (error is InvalidBackupException) {
      return DataTransferPhaseOutcome.failed(
        error: 'Invalid backup archive',
        message: error.message,
        reason: error.reason,
      );
    }
    if (error is _LocalExportException) {
      if (error.cause is DataExportOwnershipChangedException) {
        return DataTransferPhaseOutcome.failed(
          error: 'ownership_changed',
          message: DataExportOwnershipChangedException.retryMessage,
          reason: 'ownership_changed',
        );
      }
      return DataTransferPhaseOutcome.failed(
        error: 'Local export failed',
        message: '${error.cause}',
        reason: 'local_export_failed',
      );
    }
    if (error is SyncTargetException) {
      return DataTransferPhaseOutcome.failed(
        error: error.error,
        message: error.message,
        reason: 'target_error',
        statusCode: error.statusCode,
      );
    }
    if (error is http.RequestAbortedException) {
      return DataTransferPhaseOutcome.failed(
        error: 'Target unreachable',
        message: 'Request timed out',
        reason: 'timeout',
      );
    }
    if (error is http.ClientException) {
      return DataTransferPhaseOutcome.failed(
        error: 'Target unreachable',
        message: error.message,
        reason: 'target_unreachable',
      );
    }
    if (error is TimeoutException) {
      return DataTransferPhaseOutcome.failed(
        error: 'Target unreachable',
        message: 'Request timed out',
        reason: 'timeout',
      );
    }
    return DataTransferPhaseOutcome.failed(
      error: 'Sync failed',
      message: '$error',
      reason: 'unexpected_error',
    );
  }

  Future<String> _readBoundedResponse(
    Stream<List<int>> stream,
    int maxBytes,
    Duration idleTimeout,
    Duration overallTimeout,
  ) async {
    final builder = BytesBuilder(copy: false);
    final done = Completer<String>();
    StreamSubscription<List<int>>? sub;
    sub = stream
        .timeout(idleTimeout)
        .listen(
          (chunk) {
            builder.add(chunk);
            if (builder.length > maxBytes) {
              sub?.cancel();
              done.completeError(
                SyncTargetException(
                  'Target error',
                  'Target response is too large.',
                ),
              );
            }
          },
          onError: (Object e, StackTrace st) => done.completeError(e, st),
          onDone: () => done.complete(utf8.decode(builder.takeBytes())),
          cancelOnError: true,
        );
    try {
      return await done.future.timeout(overallTimeout);
    } finally {
      await sub.cancel();
    }
  }

  _SectionsResult _parseSections(dynamic value) {
    if (value == null) return const _SectionsResult(null);
    if (value is! List || value.any((section) => section is! String)) {
      return _SectionsResult.errorResult({
        'error': 'Invalid sections value',
        'message': 'sections must be an array of section names',
      });
    }

    final sections = <String>[];
    for (final section in value.cast<String>()) {
      if (!sections.contains(section)) sections.add(section);
    }
    if (sections.isEmpty) {
      return _SectionsResult.errorResult({
        'error': 'Invalid sections value',
        'message': 'sections must not be empty',
      });
    }
    final unknown = sections
        .where((section) => !_exportHandler.sectionKeys.contains(section))
        .toList(growable: false);
    if (unknown.isNotEmpty) {
      return _SectionsResult.errorResult({
        'error': 'Unknown section',
        'message': 'Unknown data section(s): ${unknown.join(', ')}',
      });
    }
    return _SectionsResult(sections);
  }

  Uri? _parseTarget(String target) {
    final uri = Uri.tryParse(target);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return uri;
  }

  SyncMode? _parseMode(String value) => switch (value) {
    'pull' => SyncMode.pull,
    'push' => SyncMode.push,
    'two_way' => SyncMode.twoWay,
    _ => null,
  };

  String _wireMode(SyncMode mode) => switch (mode) {
    SyncMode.pull => 'pull',
    SyncMode.push => 'push',
    SyncMode.twoWay => 'two_way',
  };

  ConflictStrategy? _parseStrategy(String value) => switch (value) {
    'skip' => ConflictStrategy.skip,
    'overwrite' => ConflictStrategy.overwrite,
    _ => null,
  };
}

class _SectionsResult {
  final List<String>? sections;
  final Map<String, dynamic>? error;

  const _SectionsResult(this.sections) : error = null;

  const _SectionsResult.errorResult(this.error) : sections = null;
}
