typedef McpToolHandler = Future<Object?> Function(Map<String, dynamic> args);

typedef McpActivitySummarizer = String Function(
  Map<String, dynamic> args,
  Object? result,
);

typedef McpResourceReader = Future<Object?> Function();

class McpToolDefinition {
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;
  final McpToolHandler handler;
  final McpActivitySummarizer? summarize;

  const McpToolDefinition({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.handler,
    this.summarize,
  });

  Map<String, dynamic> toSchemaJson() => {
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
  };
}

class McpResourceDefinition {
  final String uri;
  final String name;
  final String description;
  final String mimeType;
  final McpResourceReader read;

  const McpResourceDefinition({
    required this.uri,
    required this.name,
    required this.description,
    required this.read,
    this.mimeType = 'application/json',
  });

  Map<String, dynamic> toListJson() => {
    'uri': uri,
    'name': name,
    'description': description,
    'mimeType': mimeType,
  };
}

class McpActivityEntry {
  final DateTime timestamp;
  final String toolName;
  final String summary;
  final bool ok;
  final int durationMs;

  const McpActivityEntry({
    required this.timestamp,
    required this.toolName,
    required this.summary,
    required this.ok,
    required this.durationMs,
  });

  Map<String, dynamic> toJson() => {
    'timestamp': timestamp.toIso8601String(),
    'toolName': toolName,
    'summary': summary,
    'ok': ok,
    'durationMs': durationMs,
  };
}

class McpToolException implements Exception {
  final String message;

  const McpToolException(this.message);

  @override
  String toString() => 'McpToolException: $message';
}

abstract final class JsonRpcErrorCode {
  static const int parseError = -32700;
  static const int invalidRequest = -32600;
  static const int methodNotFound = -32601;
  static const int invalidParams = -32602;
  static const int internalError = -32603;
  static const int resourceNotFound = -32002;
}
