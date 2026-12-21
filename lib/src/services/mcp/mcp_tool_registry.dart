import 'package:reaprime/src/services/mcp/mcp_models.dart';

class McpToolRegistry {
  final Map<String, McpToolDefinition> _tools = {};

  void register(McpToolDefinition tool) {
    _tools[tool.name] = tool;
  }

  void registerAll(Iterable<McpToolDefinition> tools) {
    for (final tool in tools) {
      register(tool);
    }
  }

  bool unregister(String name) => _tools.remove(name) != null;

  McpToolDefinition? lookup(String name) => _tools[name];

  bool contains(String name) => _tools.containsKey(name);

  List<McpToolDefinition> get tools => List.unmodifiable(_tools.values);

  List<String> get names => List.unmodifiable(_tools.keys);

  List<Map<String, dynamic>> toSchemaList() =>
      _tools.values.map((tool) => tool.toSchemaJson()).toList();
}

class McpResourceRegistry {
  final Map<String, McpResourceDefinition> _resources = {};

  void register(McpResourceDefinition resource) {
    _resources[resource.uri] = resource;
  }

  bool unregister(String uri) => _resources.remove(uri) != null;

  McpResourceDefinition? lookup(String uri) => _resources[uri];

  List<McpResourceDefinition> get resources =>
      List.unmodifiable(_resources.values);

  List<Map<String, dynamic>> toListJson() =>
      _resources.values.map((resource) => resource.toListJson()).toList();
}
