import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/mcp/mcp_auth_token_store.dart';
import 'package:reaprime/src/services/mcp/mcp_models.dart';
import 'package:reaprime/src/services/mcp/mcp_tool_registry.dart';

export 'package:reaprime/src/services/mcp/mcp_auth_token_store.dart';
export 'package:reaprime/src/services/mcp/mcp_models.dart';
export 'package:reaprime/src/services/mcp/mcp_tool_registry.dart';

const int defaultMcpPort = 8765;
const String mcpProtocolVersion = '2025-03-26';
const String mcpServerName = 'decaid-tablet';
const String mcpServerVersion = '1.0.0';
const String mcpHealthServerName = 'decaid-mcp';
const int mcpActivityCapacity = 50;
const String mcpInternalToolErrorMessage = 'Internal tool error';
const int _maxRequestBodyBytes = 1024 * 1024;
const int _maxSummaryLength = 160;

class McpServerService extends ChangeNotifier {
  final McpToolRegistry registry;
  final McpResourceRegistry resourceRegistry;
  final McpAuthTokenStore? authTokenStore;
  final Set<String> allowedOrigins;
  final DateTime Function() _clock;
  final Logger _log = Logger('McpServerService');
  final ListQueue<McpActivityEntry> _activity = ListQueue();

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _requestSubscription;
  bool _disposed = false;
  String? _authToken;

  McpServerService({
    McpToolRegistry? registry,
    McpResourceRegistry? resourceRegistry,
    this._authToken,
    this.authTokenStore,
    Set<String> allowedOrigins = const {},
    DateTime Function()? clock,
  }) : registry = registry ?? McpToolRegistry(),
       resourceRegistry = resourceRegistry ?? McpResourceRegistry(),
       allowedOrigins = Set.unmodifiable(allowedOrigins),
       _clock = clock ?? DateTime.now;

  bool get isRunning => _server != null;

  String? get authToken => _authToken;

  bool get canRegenerateAuthToken => authTokenStore != null;

  Future<String> regenerateAuthToken() async {
    final token = generateMcpAuthToken();
    await authTokenStore?.write(token);
    _authToken = token;
    _notify();
    return token;
  }

  int? get boundPort => _server?.port;

  List<McpToolDefinition> get tools => registry.tools;

  List<McpActivityEntry> get recentActivity =>
      List.unmodifiable(_activity.toList().reversed);

  Future<void> start({int port = defaultMcpPort}) async {
    if (_server != null) {
      if (port != 0 && _server!.port == port) return;
      await stop();
    }
    final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server = server;
    _requestSubscription = server.listen(
      (request) => unawaited(_handleRequest(request)),
      onError: (Object error, StackTrace stackTrace) =>
          _log.warning('MCP server stream error', error, stackTrace),
    );
    _log.info('MCP server listening on port ${server.port}');
    _notify();
  }

  Future<void> stop() async {
    final server = _server;
    if (server == null) return;
    _server = null;
    await _requestSubscription?.cancel();
    _requestSubscription = null;
    await server.close(force: true);
    _log.info('MCP server stopped');
    _notify();
  }

  void clearActivity() {
    _activity.clear();
    _notify();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }

  Future<Map<String, dynamic>?> handleJsonRpcMessage(Object? message) async {
    if (message is! Map<String, dynamic>) {
      return _errorResponse(
        null,
        JsonRpcErrorCode.invalidRequest,
        'Invalid Request',
      );
    }
    final id = message['id'];
    final method = message['method'];
    final isNotification = !message.containsKey('id');
    if (message['jsonrpc'] != '2.0' || method is! String) {
      return _errorResponse(
        id,
        JsonRpcErrorCode.invalidRequest,
        'Invalid Request',
      );
    }
    if (isNotification) return null;
    final params = switch (message['params']) {
      null => <String, dynamic>{},
      final Map<String, dynamic> map => map,
      _ => null,
    };
    if (params == null) {
      return _errorResponse(
        id,
        JsonRpcErrorCode.invalidParams,
        'Invalid params',
      );
    }
    try {
      final result = await _dispatch(method, params);
      return {'jsonrpc': '2.0', 'id': id, 'result': result};
    } on _JsonRpcError catch (error) {
      return _errorResponse(id, error.code, error.message);
    } catch (error, stackTrace) {
      _log.warning('MCP method $method failed', error, stackTrace);
      return _errorResponse(
        id,
        JsonRpcErrorCode.internalError,
        mcpInternalToolErrorMessage,
      );
    }
  }

  Future<Object?> _dispatch(String method, Map<String, dynamic> params) {
    switch (method) {
      case 'initialize':
        return Future.value(_initializeResult());
      case 'ping':
        return Future.value(<String, dynamic>{});
      case 'tools/list':
        return Future.value({'tools': registry.toSchemaList()});
      case 'tools/call':
        return _callTool(params);
      case 'resources/list':
        return Future.value({'resources': resourceRegistry.toListJson()});
      case 'resources/read':
        return _readResource(params);
      default:
        throw _JsonRpcError(
          JsonRpcErrorCode.methodNotFound,
          'Method not found: $method',
        );
    }
  }

  Map<String, dynamic> _initializeResult() => {
    'protocolVersion': mcpProtocolVersion,
    'capabilities': {'tools': <String, dynamic>{}, 'resources': {}},
    'serverInfo': {'name': mcpServerName, 'version': mcpServerVersion},
  };

  Future<Map<String, dynamic>> _callTool(Map<String, dynamic> params) async {
    final name = params['name'];
    if (name is! String) {
      throw _JsonRpcError(JsonRpcErrorCode.invalidParams, 'Missing tool name');
    }
    final tool = registry.lookup(name);
    if (tool == null) {
      throw _JsonRpcError(
        JsonRpcErrorCode.invalidParams,
        'Unknown tool: $name',
      );
    }
    final rawArgs = params['arguments'];
    final args = rawArgs is Map<String, dynamic>
        ? rawArgs
        : <String, dynamic>{};
    final stopwatch = Stopwatch()..start();
    final timestamp = _clock();
    try {
      final result = await tool.handler(args);
      stopwatch.stop();
      _recordActivity(
        McpActivityEntry(
          timestamp: timestamp,
          toolName: name,
          summary: _summarize(tool, args, result),
          ok: true,
          durationMs: stopwatch.elapsedMilliseconds,
        ),
      );
      return _toolResult(result, isError: false);
    } catch (error, stackTrace) {
      stopwatch.stop();
      final message = error is McpToolException
          ? error.message
          : mcpInternalToolErrorMessage;
      if (error is! McpToolException) {
        _log.warning('MCP tool $name failed', error, stackTrace);
      }
      _recordActivity(
        McpActivityEntry(
          timestamp: timestamp,
          toolName: name,
          summary: _truncate(message),
          ok: false,
          durationMs: stopwatch.elapsedMilliseconds,
        ),
      );
      return _toolResult({'error': message}, isError: true);
    }
  }

  Map<String, dynamic> _toolResult(Object? result, {required bool isError}) => {
    'content': [
      {'type': 'text', 'text': jsonEncode(result)},
    ],
    'isError': isError,
  };

  String _summarize(
    McpToolDefinition tool,
    Map<String, dynamic> args,
    Object? result,
  ) {
    final summarize = tool.summarize;
    if (summarize != null) return _truncate(summarize(args, result));
    if (args.isEmpty) return tool.name;
    return _truncate('${tool.name} ${jsonEncode(args)}');
  }

  String _truncate(String text) => text.length <= _maxSummaryLength
      ? text
      : '${text.substring(0, _maxSummaryLength - 3)}...';

  Future<Map<String, dynamic>> _readResource(
    Map<String, dynamic> params,
  ) async {
    final uri = params['uri'];
    if (uri is! String) {
      throw _JsonRpcError(
        JsonRpcErrorCode.invalidParams,
        'Missing resource uri',
      );
    }
    final resource = resourceRegistry.lookup(uri);
    if (resource == null) {
      throw _JsonRpcError(
        JsonRpcErrorCode.resourceNotFound,
        'Resource not found: $uri',
      );
    }
    final value = await resource.read();
    return {
      'contents': [
        {'uri': uri, 'mimeType': resource.mimeType, 'text': jsonEncode(value)},
      ],
    };
  }

  void _recordActivity(McpActivityEntry entry) {
    _activity.addLast(entry);
    while (_activity.length > mcpActivityCapacity) {
      _activity.removeFirst();
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Map<String, dynamic> _errorResponse(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    try {
      final origin = request.headers.value('origin');
      if (origin != null && !_isOriginAllowed(origin)) {
        await _sendJson(response, HttpStatus.forbidden, {
          'error': 'Origin not allowed',
        });
        return;
      }
      _applyCors(response, origin);
      final path = request.uri.path;
      if (request.method == 'OPTIONS') {
        response.statusCode = HttpStatus.noContent;
        await response.close();
        return;
      }
      if (!_isAuthorized(request)) {
        await _sendJson(response, HttpStatus.unauthorized, {
          'error': 'Unauthorized',
        });
        return;
      }
      if (path == '/health' && request.method == 'GET') {
        await _sendJson(response, HttpStatus.ok, {
          'status': 'ok',
          'server': mcpHealthServerName,
          'tools': registry.names,
        });
        return;
      }
      if (path == '/mcp' && request.method == 'POST') {
        await _handleMcpPost(request);
        return;
      }
      if (path == '/mcp') {
        response.headers.set('Allow', 'POST, OPTIONS');
        await _sendJson(response, HttpStatus.methodNotAllowed, {
          'error': 'Method not allowed',
        });
        return;
      }
      await _sendJson(response, HttpStatus.notFound, {'error': 'Not found'});
    } catch (error, stackTrace) {
      _log.warning('MCP request failed', error, stackTrace);
      try {
        await _sendJson(response, HttpStatus.internalServerError, {
          'error': 'Internal server error',
        });
      } catch (_) {}
    }
  }

  Future<void> _handleMcpPost(HttpRequest request) async {
    final response = request.response;
    final body = await _readBody(request);
    if (body == null) {
      await _sendJson(
        response,
        HttpStatus.requestEntityTooLarge,
        _errorResponse(
          null,
          JsonRpcErrorCode.invalidRequest,
          'Request too large',
        ),
      );
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      await _sendJson(
        response,
        HttpStatus.badRequest,
        _errorResponse(null, JsonRpcErrorCode.parseError, 'Parse error'),
      );
      return;
    }
    if (decoded is List) {
      await _handleBatch(response, decoded);
      return;
    }
    final reply = await handleJsonRpcMessage(decoded);
    if (reply == null) {
      response.statusCode = HttpStatus.accepted;
      await response.close();
      return;
    }
    await _sendJson(response, HttpStatus.ok, reply);
  }

  Future<void> _handleBatch(HttpResponse response, List<Object?> batch) async {
    if (batch.isEmpty) {
      await _sendJson(
        response,
        HttpStatus.badRequest,
        _errorResponse(null, JsonRpcErrorCode.invalidRequest, 'Empty batch'),
      );
      return;
    }
    final replies = <Map<String, dynamic>>[];
    for (final message in batch) {
      final reply = await handleJsonRpcMessage(message);
      if (reply != null) replies.add(reply);
    }
    if (replies.isEmpty) {
      response.statusCode = HttpStatus.accepted;
      await response.close();
      return;
    }
    await _sendJson(response, HttpStatus.ok, replies);
  }

  Future<String?> _readBody(HttpRequest request) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > _maxRequestBodyBytes) return null;
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  bool _isAuthorized(HttpRequest request) {
    final token = _authToken;
    if (token == null || token.isEmpty) return true;
    return request.headers.value(HttpHeaders.authorizationHeader) ==
        'Bearer $token';
  }

  bool _isOriginAllowed(String origin) {
    if (allowedOrigins.contains(origin) || allowedOrigins.contains('*')) {
      return true;
    }
    if (origin == 'null') return false;
    final host = Uri.tryParse(origin)?.host;
    return host == 'localhost' || host == '127.0.0.1' || host == '::1';
  }

  void _applyCors(HttpResponse response, String? origin) {
    final headers = response.headers;
    headers.set('Access-Control-Allow-Origin', origin ?? '*');
    headers.set('Vary', 'Origin');
    headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    headers.set(
      'Access-Control-Allow-Headers',
      'Content-Type, Accept, Authorization, Mcp-Session-Id, '
          'Mcp-Protocol-Version',
    );
    headers.set('Access-Control-Expose-Headers', 'Mcp-Session-Id');
    headers.set('Access-Control-Max-Age', '600');
  }

  Future<void> _sendJson(HttpResponse response, int status, Object? body) {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    return response.close();
  }
}

class _JsonRpcError implements Exception {
  final int code;
  final String message;

  const _JsonRpcError(this.code, this.message);
}
