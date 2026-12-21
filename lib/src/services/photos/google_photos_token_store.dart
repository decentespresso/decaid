import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:reaprime/src/services/photos/google_photos_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String googlePhotosCredentialsKey = 'photos.google.credentials';

abstract interface class GooglePhotosTokenStore {
  Future<GooglePhotosCredentials?> read();
  Future<void> write(GooglePhotosCredentials credentials);
  Future<void> clear();
}

GooglePhotosCredentials? _decode(String? raw) {
  if (raw == null) return null;
  try {
    return GooglePhotosCredentials.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
  } catch (_) {
    return null;
  }
}

class SharedPreferencesGooglePhotosTokenStore
    implements GooglePhotosTokenStore {
  final SharedPreferences preferences;

  const SharedPreferencesGooglePhotosTokenStore(this.preferences);

  @override
  Future<GooglePhotosCredentials?> read() async =>
      _decode(preferences.getString(googlePhotosCredentialsKey));

  @override
  Future<void> write(GooglePhotosCredentials credentials) => preferences
      .setString(googlePhotosCredentialsKey, jsonEncode(credentials.toJson()));

  @override
  Future<void> clear() => preferences.remove(googlePhotosCredentialsKey);
}

class SecureGooglePhotosTokenStore implements GooglePhotosTokenStore {
  final FlutterSecureStorage storage;

  const SecureGooglePhotosTokenStore([
    this.storage = const FlutterSecureStorage(),
  ]);

  @override
  Future<GooglePhotosCredentials?> read() async =>
      _decode(await storage.read(key: googlePhotosCredentialsKey));

  @override
  Future<void> write(GooglePhotosCredentials credentials) => storage.write(
    key: googlePhotosCredentialsKey,
    value: jsonEncode(credentials.toJson()),
  );

  @override
  Future<void> clear() => storage.delete(key: googlePhotosCredentialsKey);
}
