import 'package:path/path.dart' as p;

class GooglePhotosException implements Exception {
  final String message;
  final int? statusCode;
  final String? errorCode;

  const GooglePhotosException(this.message, {this.statusCode, this.errorCode});

  @override
  String toString() => 'GooglePhotosException: $message';
}

const String relayClientIdSentinel = 'decaid-google-photos-relay';

class GooglePhotosCredentials {
  final String clientId;
  final String? clientSecret;
  final String? accessToken;
  final String? refreshToken;
  final DateTime? tokenExpiry;
  final bool viaRelay;

  const GooglePhotosCredentials({
    required this.clientId,
    this.clientSecret,
    this.accessToken,
    this.refreshToken,
    this.tokenExpiry,
    this.viaRelay = false,
  });

  bool get hasTokens => accessToken != null || refreshToken != null;

  GooglePhotosCredentials withTokens({
    required String accessToken,
    required DateTime tokenExpiry,
    String? refreshToken,
  }) => GooglePhotosCredentials(
    clientId: clientId,
    clientSecret: clientSecret,
    accessToken: accessToken,
    refreshToken: refreshToken ?? this.refreshToken,
    tokenExpiry: tokenExpiry,
    viaRelay: viaRelay,
  );

  GooglePhotosCredentials withoutTokens() => GooglePhotosCredentials(
    clientId: clientId,
    clientSecret: clientSecret,
    viaRelay: viaRelay,
  );

  factory GooglePhotosCredentials.fromJson(Map<String, dynamic> json) =>
      GooglePhotosCredentials(
        clientId: json['clientId'] as String,
        clientSecret: json['clientSecret'] as String?,
        accessToken: json['accessToken'] as String?,
        refreshToken: json['refreshToken'] as String?,
        tokenExpiry: json['tokenExpiry'] is String
            ? DateTime.tryParse(json['tokenExpiry'] as String)
            : null,
        viaRelay: json['viaRelay'] == true,
      );

  Map<String, dynamic> toJson() => {
    'clientId': clientId,
    if (clientSecret != null) 'clientSecret': clientSecret,
    if (accessToken != null) 'accessToken': accessToken,
    if (refreshToken != null) 'refreshToken': refreshToken,
    if (tokenExpiry != null) 'tokenExpiry': tokenExpiry!.toIso8601String(),
    if (viaRelay) 'viaRelay': true,
  };
}

class DeviceSignInChallenge {
  final String deviceCode;
  final String userCode;
  final Uri verificationUrl;
  final Uri verificationUriComplete;
  final DateTime expiresAt;
  final Duration interval;

  DeviceSignInChallenge({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUrl,
    required this.expiresAt,
    required this.interval,
    Uri? verificationUriComplete,
  }) : verificationUriComplete = withUserCode(
         verificationUriComplete ?? verificationUrl,
         userCode,
       );

  DeviceSignInChallenge withInterval(Duration interval) =>
      DeviceSignInChallenge(
        deviceCode: deviceCode,
        userCode: userCode,
        verificationUrl: verificationUrl,
        verificationUriComplete: verificationUriComplete,
        expiresAt: expiresAt,
        interval: interval,
      );

  static Uri withUserCode(Uri uri, String userCode) {
    if (uri.queryParameters.containsKey('user_code')) return uri;
    final separator = uri.hasQuery && uri.query.isNotEmpty ? '&' : '?';
    final base = uri.removeFragment().toString().replaceFirst(
      RegExp(r'\?$'),
      '',
    );
    final fragment = uri.hasFragment ? '#${uri.fragment}' : '';
    return Uri.parse(
      '$base${separator}user_code=${Uri.encodeQueryComponent(userCode)}$fragment',
    );
  }
}

class RelayConnectChallenge {
  final String sessionId;
  final Uri qrUrl;
  final DateTime expiresAt;
  final Duration pollInterval;

  const RelayConnectChallenge({
    required this.sessionId,
    required this.qrUrl,
    required this.expiresAt,
    required this.pollInterval,
  });
}

enum RelayConnectStatus { idle, pending, ready, failed, expired }

enum DeviceSignInStatus { idle, pending, slowDown, approved, denied, expired }

class PkceAuthorizationRequest {
  final Uri authorizationUrl;
  final Uri redirectUri;
  final String codeVerifier;
  final String state;

  const PkceAuthorizationRequest({
    required this.authorizationUrl,
    required this.redirectUri,
    required this.codeVerifier,
    required this.state,
  });
}

class PickerSessionState {
  final String id;
  final Uri pickerUri;
  final bool isPolling;
  final String statusMessage;
  final Duration pollInterval;
  final DateTime? expiresAt;
  final bool isComplete;
  final int importedCount;

  const PickerSessionState({
    required this.id,
    required this.pickerUri,
    required this.isPolling,
    required this.statusMessage,
    required this.pollInterval,
    this.expiresAt,
    this.isComplete = false,
    this.importedCount = 0,
  });

  PickerSessionState copyWith({
    bool? isPolling,
    String? statusMessage,
    bool? isComplete,
    int? importedCount,
    Duration? pollInterval,
    DateTime? expiresAt,
  }) => PickerSessionState(
    id: id,
    pickerUri: pickerUri,
    isPolling: isPolling ?? this.isPolling,
    statusMessage: statusMessage ?? this.statusMessage,
    pollInterval: pollInterval ?? this.pollInterval,
    expiresAt: expiresAt ?? this.expiresAt,
    isComplete: isComplete ?? this.isComplete,
    importedCount: importedCount ?? this.importedCount,
  );
}

class PickedMediaItem {
  final String id;
  final String baseUrl;
  final String filename;
  final String mimeType;
  final DateTime? createTime;

  const PickedMediaItem({
    required this.id,
    required this.baseUrl,
    required this.filename,
    required this.mimeType,
    this.createTime,
  });

  bool get isPhoto => mimeType.startsWith('image/');

  static PickedMediaItem? tryParse(Map<String, dynamic> json) {
    final file = json['mediaFile'] is Map<String, dynamic>
        ? json['mediaFile'] as Map<String, dynamic>
        : json;
    final id = json['id'];
    final baseUrl = file['baseUrl'];
    if (id is! String || baseUrl is! String) return null;
    final type = json['type'];
    final mimeType =
        file['mimeType'] as String? ??
        (type == 'VIDEO' ? 'video/mp4' : 'image/jpeg');
    return PickedMediaItem(
      id: id,
      baseUrl: baseUrl,
      filename: file['filename'] as String? ?? '$id.jpg',
      mimeType: mimeType,
      createTime: json['createTime'] is String
          ? DateTime.tryParse(json['createTime'] as String)
          : null,
    );
  }
}

enum CachedPhotoSource { googlePhotos, local }

class CachedPhoto {
  final String id;
  final String localPath;
  final String filename;
  final DateTime addedAt;
  final int bytes;
  final CachedPhotoSource source;

  const CachedPhoto({
    required this.id,
    required this.localPath,
    required this.filename,
    required this.addedAt,
    required this.bytes,
    required this.source,
  });

  factory CachedPhoto.fromManifestJson(
    Map<String, dynamic> json, {
    required String photosDirectory,
  }) => CachedPhoto(
    id: json['id'] as String,
    localPath: p.join(photosDirectory, json['file'] as String),
    filename: json['filename'] as String,
    addedAt: DateTime.parse(json['addedAt'] as String),
    bytes: json['bytes'] as int,
    source: CachedPhotoSource.values.firstWhere(
      (source) => source.name == json['source'],
      orElse: () => CachedPhotoSource.googlePhotos,
    ),
  );

  Map<String, dynamic> toManifestJson() => {
    'id': id,
    'file': p.basename(localPath),
    'filename': filename,
    'addedAt': addedAt.toIso8601String(),
    'bytes': bytes,
    'source': source.name,
  };
}
