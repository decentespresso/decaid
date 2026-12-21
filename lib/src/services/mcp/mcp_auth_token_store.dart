import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String mcpAuthTokenKey = 'mcp.server.authToken';
const int mcpAuthTokenBytes = 32;

final Logger _log = Logger('McpAuthTokenStore');

abstract interface class McpAuthTokenStore {
  Future<String?> read();
  Future<void> write(String token);
}

class SecureMcpAuthTokenStore implements McpAuthTokenStore {
  final FlutterSecureStorage storage;

  const SecureMcpAuthTokenStore([this.storage = const FlutterSecureStorage()]);

  @override
  Future<String?> read() => storage.read(key: mcpAuthTokenKey);

  @override
  Future<void> write(String token) =>
      storage.write(key: mcpAuthTokenKey, value: token);
}

class SharedPreferencesMcpAuthTokenStore implements McpAuthTokenStore {
  final SharedPreferences preferences;

  const SharedPreferencesMcpAuthTokenStore(this.preferences);

  @override
  Future<String?> read() async => preferences.getString(mcpAuthTokenKey);

  @override
  Future<void> write(String token) =>
      preferences.setString(mcpAuthTokenKey, token);
}

class InMemoryMcpAuthTokenStore implements McpAuthTokenStore {
  String? token;

  InMemoryMcpAuthTokenStore([this.token]);

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String token) async => this.token = token;
}

class FallbackMcpAuthTokenStore implements McpAuthTokenStore {
  final McpAuthTokenStore primary;
  final McpAuthTokenStore fallback;

  const FallbackMcpAuthTokenStore({
    required this.primary,
    required this.fallback,
  });

  @override
  Future<String?> read() async {
    try {
      final token = await primary.read();
      if (_isUsable(token)) return token;
    } catch (error) {
      _log.warning('Secure MCP token storage unavailable for read: $error');
    }
    return fallback.read();
  }

  @override
  Future<void> write(String token) async {
    try {
      await primary.write(token);
    } catch (error) {
      _log.warning('Secure MCP token storage unavailable for write: $error');
      await fallback.write(token);
    }
  }
}

String generateMcpAuthToken([Random? random]) {
  final source = random ?? Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < mcpAuthTokenBytes; i++) {
    buffer.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

Future<String> loadOrCreateMcpAuthToken(
  McpAuthTokenStore store, {
  Random? random,
}) async {
  try {
    final existing = await store.read();
    if (_isUsable(existing)) return existing!;
  } catch (error) {
    _log.warning('Could not read MCP auth token: $error');
  }
  final token = generateMcpAuthToken(random);
  try {
    await store.write(token);
  } catch (error) {
    _log.warning('Could not persist MCP auth token: $error');
  }
  return token;
}

bool _isUsable(String? token) => token != null && token.trim().isNotEmpty;
