import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:reaprime/src/services/photos/google_photos_models.dart';
import 'package:reaprime/src/services/photos/google_photos_token_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

export 'package:reaprime/src/services/photos/google_photos_models.dart';
export 'package:reaprime/src/services/photos/google_photos_token_store.dart';

const String googlePhotosPickerScope =
    'https://www.googleapis.com/auth/photospicker.mediaitems.readonly';
const String photosCacheDirectoryName = 'cached_photos';
const String photosManifestFileName = 'photos_cache.json';
const String photosIntervalPrefKey = 'photos.slideIntervalSeconds';
const int defaultSlideIntervalSeconds = 60;
const int minSlideIntervalSeconds = 5;
const int maxSlideIntervalSeconds = 3600;
const String photoDownloadSizeSuffix = '=w1280-h800';
const int defaultMaxCachedPhotos = 500;
const int defaultMaxCacheBytes = 500 * 1024 * 1024;
const Set<String> _heifMajorBrands = {'heic', 'heix', 'hevc', 'mif1', 'msf1'};
const List<String> _trustedGoogleHostSuffixes = [
  '.googleusercontent.com',
  '.googleapis.com',
];

final Uri googleDeviceCodeEndpoint = Uri.parse(
  'https://oauth2.googleapis.com/device/code',
);
final Uri googleTokenEndpoint = Uri.parse(
  'https://oauth2.googleapis.com/token',
);
final Uri googleRevokeEndpoint = Uri.parse(
  'https://oauth2.googleapis.com/revoke',
);
final Uri googleAuthorizationEndpoint = Uri.parse(
  'https://accounts.google.com/o/oauth2/v2/auth',
);
const String googlePhotosPickerApiBase =
    'https://photospicker.googleapis.com/v1';
const String buildDefaultGooglePhotosClientId = String.fromEnvironment(
  'GOOGLE_PHOTOS_CLIENT_ID',
  defaultValue: '',
);
const String buildDefaultGooglePhotosClientSecret = String.fromEnvironment(
  'GOOGLE_PHOTOS_CLIENT_SECRET',
  defaultValue: '',
);
const String buildDefaultGooglePhotosRelayUrl = String.fromEnvironment(
  'GOOGLE_PHOTOS_RELAY_URL',
  defaultValue: '',
);
const Set<String> _loopbackRelayHosts = {'127.0.0.1', 'localhost'};

String normalizeRelayBaseUrl(String? raw) {
  final trimmed = (raw ?? '').trim().replaceFirst(RegExp(r'/+$'), '');
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return '';
  if (uri.hasQuery || uri.hasFragment) return '';
  final secure = uri.scheme == 'https';
  final loopback =
      uri.scheme == 'http' && _loopbackRelayHosts.contains(uri.host);
  return secure || loopback ? trimmed : '';
}

Future<Directory> defaultPhotosCacheRoot() => getApplicationSupportDirectory();

class GooglePhotosPickerService extends ChangeNotifier {
  final SharedPreferences _preferences;
  final GooglePhotosTokenStore _tokenStore;
  final Directory cacheRoot;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _clock;
  final Random _random;
  final bool autoPoll;
  final bool autoAdvance;
  final int maxItemsPerSession;
  final int maxCachedPhotos;
  final int maxCacheBytes;
  final Duration requestTimeout;
  final String defaultClientId;
  final String defaultClientSecret;
  final String relayBaseUrl;
  final Logger _log = Logger('GooglePhotosPickerService');

  GooglePhotosCredentials? _credentials;
  DeviceSignInChallenge? _deviceSignIn;
  RelayConnectChallenge? _relayConnect;
  String? _relayClaimSecret;
  PickerSessionState? _pickerSession;
  DateTime? _pickerTimeoutAt;
  List<CachedPhoto> _photos = [];
  int _currentIndex = 0;
  bool _isPaused = false;
  bool _shuffleEnabled;
  int _slideIntervalSeconds = defaultSlideIntervalSeconds;
  String? _lastError;
  final List<int> _shuffleDeck = [];
  final List<String> _history = [];
  Timer? _slideTimer;
  Timer? _devicePollTimer;
  Timer? _pickerPollTimer;
  Timer? _relayPollTimer;
  bool _pickerPollInFlight = false;
  bool _devicePollInFlight = false;
  bool _relayPollInFlight = false;
  bool _disposed = false;

  GooglePhotosPickerService({
    required this._preferences,
    required this.cacheRoot,
    GooglePhotosTokenStore? tokenStore,
    http.Client? client,
    DateTime Function()? clock,
    Random? random,
    this.autoPoll = true,
    this.autoAdvance = true,
    this.maxItemsPerSession = 200,
    this.maxCachedPhotos = defaultMaxCachedPhotos,
    this.maxCacheBytes = defaultMaxCacheBytes,
    this.requestTimeout = const Duration(seconds: 30),
    String defaultClientId = buildDefaultGooglePhotosClientId,
    String defaultClientSecret = buildDefaultGooglePhotosClientSecret,
    String? defaultRelayBaseUrl = buildDefaultGooglePhotosRelayUrl,
    this._shuffleEnabled = true,
  }) : defaultClientId = defaultClientId.trim(),
       defaultClientSecret = defaultClientSecret.trim(),
       relayBaseUrl = normalizeRelayBaseUrl(defaultRelayBaseUrl),
       _tokenStore =
           tokenStore ?? SharedPreferencesGooglePhotosTokenStore(_preferences),
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random();

  Directory get photosDirectory =>
      Directory(p.join(cacheRoot.path, photosCacheDirectoryName));
  File get manifestFile => File(p.join(cacheRoot.path, photosManifestFileName));

  List<CachedPhoto> get cachedPhotos => List.unmodifiable(_photos);
  int get currentIndex => _currentIndex;
  CachedPhoto? get currentPhoto =>
      _photos.isEmpty ? null : _photos[_currentIndex];
  CachedPhoto? get upcomingPhoto {
    if (_photos.length < 2) return null;
    final index = _shuffleEnabled
        ? _peekShuffledIndex()
        : _nextSequentialIndex();
    return _photos[index];
  }

  bool get isPaused => _isPaused;
  bool get shuffleEnabled => _shuffleEnabled;
  int get slideIntervalSeconds => _slideIntervalSeconds;
  int get totalCacheBytes => _photos.fold(0, (sum, photo) => sum + photo.bytes);
  PickerSessionState? get activePickerSession => _pickerSession;
  DeviceSignInChallenge? get pendingDeviceSignIn => _deviceSignIn;
  RelayConnectChallenge? get pendingRelayConnect => _relayConnect;
  bool get isConfigured => _credentials != null || usesRelay;
  bool get isSignedIn => _credentials?.hasTokens ?? false;
  bool get isSignedInViaRelay => isSignedIn && _credentials!.viaRelay;
  String? get clientId => _credentials?.clientId;
  bool get hasBuildDefaultOAuthConfig => defaultClientId.isNotEmpty;
  bool get hasRelayConfig => relayBaseUrl.isNotEmpty;
  bool get usesRelay => hasRelayConfig && !hasCustomOAuthOverride;
  bool get hasCustomOAuthOverride {
    final credentials = _credentials;
    return credentials != null &&
        !credentials.viaRelay &&
        !_isBuildDefault(credentials);
  }

  GooglePhotosCredentials? get _buildDefaultCredentials =>
      hasBuildDefaultOAuthConfig
      ? GooglePhotosCredentials(
          clientId: defaultClientId,
          clientSecret: defaultClientSecret.isEmpty
              ? null
              : defaultClientSecret,
        )
      : null;

  bool _isBuildDefault(GooglePhotosCredentials credentials) {
    final defaults = _buildDefaultCredentials;
    return defaults != null &&
        credentials.clientId == defaults.clientId &&
        credentials.clientSecret == defaults.clientSecret;
  }

  String? get lastError => _lastError;

  Future<void> initialize() async {
    _slideIntervalSeconds = _clampInterval(
      _preferences.getInt(photosIntervalPrefKey) ?? defaultSlideIntervalSeconds,
    );
    try {
      _credentials = await _tokenStore.read() ?? _buildDefaultCredentials;
    } catch (error, stackTrace) {
      _log.warning('Google Photos credentials unavailable', error, stackTrace);
      _credentials = _buildDefaultCredentials;
    }
    _photos = await _loadManifest();
    _currentIndex = 0;
    _restartSlideTimer();
    _notify();
  }

  Future<void> configureOAuth({
    required String clientId,
    String? clientSecret,
  }) async {
    final trimmedId = clientId.trim();
    if (trimmedId.isEmpty) {
      throw const GooglePhotosException('clientId is required');
    }
    final secret = clientSecret?.trim();
    final existing = _credentials;
    final sameClient = existing?.clientId == trimmedId;
    _credentials = GooglePhotosCredentials(
      clientId: trimmedId,
      clientSecret: secret == null || secret.isEmpty ? null : secret,
      accessToken: sameClient ? existing!.accessToken : null,
      refreshToken: sameClient ? existing!.refreshToken : null,
      tokenExpiry: sameClient ? existing!.tokenExpiry : null,
    );
    await _persistCredentials(_credentials!);
    _notify();
  }

  Future<DeviceSignInChallenge?> startDeviceSignIn() async {
    final credentials = _credentials;
    if (credentials == null || credentials.viaRelay) {
      _setError('Configure a Google OAuth client ID first');
      return null;
    }
    try {
      final json = await _postForm(googleDeviceCodeEndpoint, {
        'client_id': credentials.clientId,
        'scope': googlePhotosPickerScope,
      });
      final challenge = DeviceSignInChallenge(
        deviceCode: json['device_code'] as String,
        userCode: json['user_code'] as String,
        verificationUrl: Uri.parse(
          (json['verification_url'] ?? json['verification_uri']) as String,
        ),
        verificationUriComplete: json['verification_uri_complete'] is String
            ? Uri.tryParse(json['verification_uri_complete'] as String)
            : null,
        expiresAt: _clock().add(
          Duration(seconds: (json['expires_in'] as num? ?? 1800).toInt()),
        ),
        interval: Duration(seconds: (json['interval'] as num? ?? 5).toInt()),
      );
      _deviceSignIn = challenge;
      _lastError = null;
      _scheduleDevicePoll();
      _notify();
      return challenge;
    } catch (error) {
      _setError('Could not start Google sign-in: ${_describe(error)}');
      return null;
    }
  }

  Future<DeviceSignInStatus> pollDeviceSignIn() async {
    final challenge = _deviceSignIn;
    final credentials = _credentials;
    if (challenge == null || credentials == null || _devicePollInFlight) {
      return challenge == null
          ? DeviceSignInStatus.idle
          : DeviceSignInStatus.pending;
    }
    if (!_clock().isBefore(challenge.expiresAt)) {
      _endDeviceSignIn('The sign-in code expired. Start again.');
      return DeviceSignInStatus.expired;
    }
    final deviceCode = challenge.deviceCode;
    final clientId = credentials.clientId;
    _devicePollInFlight = true;
    try {
      final response = await _client
          .post(
            googleTokenEndpoint,
            body: {
              'client_id': credentials.clientId,
              if (credentials.clientSecret != null)
                'client_secret': credentials.clientSecret!,
              'device_code': challenge.deviceCode,
              'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
            },
          )
          .timeout(requestTimeout);
      if (!_isCurrentDeviceSignIn(deviceCode, clientId)) {
        return DeviceSignInStatus.idle;
      }
      final json = _decodeObject(response.body);
      if (response.statusCode == 200) {
        await _storeTokenResponse(json);
        _deviceSignIn = null;
        _devicePollTimer?.cancel();
        _lastError = null;
        _notify();
        return DeviceSignInStatus.approved;
      }
      return _handleDevicePollError(json['error'] as String?, challenge);
    } catch (error) {
      if (!_isCurrentDeviceSignIn(deviceCode, clientId)) {
        return DeviceSignInStatus.idle;
      }
      _log.warning('Device sign-in poll failed', error);
      _lastError = 'Sign-in check failed: ${_describe(error)}';
      _notify();
      return DeviceSignInStatus.pending;
    } finally {
      _devicePollInFlight = false;
    }
  }

  bool _isCurrentDeviceSignIn(String deviceCode, String clientId) =>
      !_disposed &&
      _deviceSignIn?.deviceCode == deviceCode &&
      _credentials?.clientId == clientId;

  DeviceSignInStatus _handleDevicePollError(
    String? error,
    DeviceSignInChallenge challenge,
  ) {
    switch (error) {
      case 'authorization_pending':
        return DeviceSignInStatus.pending;
      case 'slow_down':
        _deviceSignIn = challenge.withInterval(
          challenge.interval + const Duration(seconds: 5),
        );
        _scheduleDevicePoll();
        return DeviceSignInStatus.slowDown;
      case 'access_denied':
        _endDeviceSignIn('Google sign-in was declined.');
        return DeviceSignInStatus.denied;
      case 'expired_token':
        _endDeviceSignIn('The sign-in code expired. Start again.');
        return DeviceSignInStatus.expired;
      default:
        _endDeviceSignIn('Google sign-in failed: ${error ?? 'unknown error'}');
        return DeviceSignInStatus.denied;
    }
  }

  void cancelDeviceSignIn() {
    _devicePollTimer?.cancel();
    _deviceSignIn = null;
    _notify();
  }

  Future<RelayConnectChallenge?> startRelayConnect() async {
    if (!usesRelay) {
      _setError('Google Photos relay is not configured');
      return null;
    }
    cancelRelayConnect();
    cancelDeviceSignIn();
    await cancelPickerSession();
    try {
      final response = await _client
          .post(
            _relayUri('/session'),
            headers: const {'Accept': 'application/json'},
          )
          .timeout(requestTimeout);
      final json = _decodeObject(response.body);
      if (response.statusCode != 200) {
        throw GooglePhotosException(
          'relay returned HTTP ${response.statusCode}',
          statusCode: response.statusCode,
        );
      }
      final sessionId = json['sessionId'];
      final claimSecret = json['claimSecret'];
      final qrUrl = json['qrUrl'] is String
          ? Uri.tryParse(json['qrUrl'] as String)
          : null;
      if (sessionId is! String ||
          claimSecret is! String ||
          qrUrl == null ||
          !_isRelayOrigin(qrUrl)) {
        throw const GooglePhotosException('relay sent an invalid session');
      }
      final pollSeconds = (json['pollIntervalSeconds'] as num? ?? 2).toInt();
      final expiresIn = (json['expiresInSeconds'] as num? ?? 600).toInt();
      final challenge = RelayConnectChallenge(
        sessionId: sessionId,
        qrUrl: qrUrl,
        expiresAt: _clock().add(Duration(seconds: expiresIn)),
        pollInterval: Duration(seconds: pollSeconds.clamp(1, 30)),
      );
      _relayConnect = challenge;
      _relayClaimSecret = claimSecret;
      _lastError = null;
      _scheduleRelayPoll();
      _notify();
      return challenge;
    } catch (error) {
      _setError('Could not start Google Photos connect: ${_describe(error)}');
      return null;
    }
  }

  Future<RelayConnectStatus> pollRelayConnect() async {
    final challenge = _relayConnect;
    final claimSecret = _relayClaimSecret;
    if (challenge == null || claimSecret == null) {
      return RelayConnectStatus.idle;
    }
    if (_relayPollInFlight) return RelayConnectStatus.pending;
    if (!_clock().isBefore(challenge.expiresAt)) {
      _endRelayConnect('The connect code expired. Start again.');
      return RelayConnectStatus.expired;
    }
    final sessionId = challenge.sessionId;
    _relayPollInFlight = true;
    try {
      final response = await _client
          .post(
            _relayUri('/claim'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({
              'sessionId': sessionId,
              'claimSecret': claimSecret,
            }),
          )
          .timeout(requestTimeout);
      if (!_isCurrentRelayConnect(sessionId)) return RelayConnectStatus.idle;
      if (response.statusCode == 202) return RelayConnectStatus.pending;
      final json = _decodeObject(response.body);
      if (response.statusCode == 200 && json['status'] == 'ready') {
        return await _completeRelayConnect(json);
      }
      if (response.statusCode == 200 && json['status'] == 'error') {
        _endRelayConnect(_relayFailureMessage(json['error']));
        return RelayConnectStatus.failed;
      }
      if (response.statusCode == 404) {
        _endRelayConnect('The connect code expired. Start again.');
        return RelayConnectStatus.expired;
      }
      if (response.statusCode >= 500) {
        _lastError = 'Connect check failed: HTTP ${response.statusCode}';
        _notify();
        return RelayConnectStatus.pending;
      }
      _endRelayConnect('Google Photos connect failed. Start again.');
      return RelayConnectStatus.failed;
    } catch (error) {
      if (!_isCurrentRelayConnect(sessionId)) return RelayConnectStatus.idle;
      _log.warning('Relay connect poll failed', error);
      _lastError = 'Connect check failed: ${_describe(error)}';
      _notify();
      return RelayConnectStatus.pending;
    } finally {
      _relayPollInFlight = false;
    }
  }

  void cancelRelayConnect() {
    _relayPollTimer?.cancel();
    final hadChallenge = _relayConnect != null;
    _relayConnect = null;
    _relayClaimSecret = null;
    if (hadChallenge) _notify();
  }

  Future<RelayConnectStatus> _completeRelayConnect(
    Map<String, dynamic> json,
  ) async {
    final accessToken = json['accessToken'];
    if (accessToken is! String || accessToken.isEmpty) {
      _endRelayConnect('Google Photos connect failed. Start again.');
      return RelayConnectStatus.failed;
    }
    _relayPollTimer?.cancel();
    _relayConnect = null;
    _relayClaimSecret = null;
    final refreshToken = json['refreshToken'];
    final expiresIn = (json['expiresIn'] as num? ?? 3600).toInt();
    _credentials = GooglePhotosCredentials(
      clientId: relayClientIdSentinel,
      viaRelay: true,
      accessToken: accessToken,
      refreshToken: refreshToken is String && refreshToken.isNotEmpty
          ? refreshToken
          : null,
      tokenExpiry: _clock().add(Duration(seconds: expiresIn)),
    );
    _lastError = null;
    _notify();
    await _persistCredentials(_credentials!);
    final pickerJson = json['pickerSession'];
    if (pickerJson is Map<String, dynamic> && !_disposed && isSignedIn) {
      try {
        _beginPickerSession(
          pickerJson,
          statusMessage: 'Pick photos on your phone, then tap Done',
        );
      } catch (error) {
        _setError('Could not open the Google Photos picker. Try again.');
      }
    }
    return RelayConnectStatus.ready;
  }

  bool _isCurrentRelayConnect(String sessionId) =>
      !_disposed && _relayConnect?.sessionId == sessionId;

  void _endRelayConnect(String message) {
    _relayPollTimer?.cancel();
    _relayConnect = null;
    _relayClaimSecret = null;
    _setError(message);
  }

  String _relayFailureMessage(Object? error) {
    if (error is String && error.isNotEmpty && error.length <= 80) {
      return 'Google Photos connect failed: $error';
    }
    return 'Google Photos connect failed. Start again.';
  }

  Uri _relayUri(String path) => Uri.parse('$relayBaseUrl$path');

  bool _isRelayOrigin(Uri uri) {
    final relay = Uri.parse(relayBaseUrl);
    return uri.scheme == relay.scheme &&
        uri.host == relay.host &&
        uri.port == relay.port &&
        uri.userInfo.isEmpty;
  }

  void _scheduleRelayPoll() {
    _relayPollTimer?.cancel();
    if (_disposed) return;
    final challenge = _relayConnect;
    if (!autoPoll || challenge == null) return;
    _relayPollTimer = Timer.periodic(challenge.pollInterval, (_) {
      unawaited(pollRelayConnect());
    });
  }

  PkceAuthorizationRequest buildPkceAuthorizationRequest(Uri redirectUri) {
    final credentials = _credentials;
    if (credentials == null) {
      throw const GooglePhotosException('Configure a client ID first');
    }
    final verifier = _randomUrlSafe(48);
    final state = _randomUrlSafe(16);
    final challenge = base64Url
        .encode(sha256.convert(ascii.encode(verifier)).bytes)
        .replaceAll('=', '');
    final url = googleAuthorizationEndpoint.replace(
      queryParameters: {
        'client_id': credentials.clientId,
        'redirect_uri': redirectUri.toString(),
        'response_type': 'code',
        'scope': googlePhotosPickerScope,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'state': state,
        'access_type': 'offline',
        'prompt': 'consent',
      },
    );
    return PkceAuthorizationRequest(
      authorizationUrl: url,
      redirectUri: redirectUri,
      codeVerifier: verifier,
      state: state,
    );
  }

  Future<bool> completePkceSignIn({
    required PkceAuthorizationRequest request,
    required String code,
    required String state,
  }) async {
    final credentials = _credentials;
    if (credentials == null || state != request.state) {
      _setError('Google sign-in could not be verified');
      return false;
    }
    try {
      final json = await _postForm(googleTokenEndpoint, {
        'client_id': credentials.clientId,
        if (credentials.clientSecret != null)
          'client_secret': credentials.clientSecret!,
        'code': code,
        'code_verifier': request.codeVerifier,
        'redirect_uri': request.redirectUri.toString(),
        'grant_type': 'authorization_code',
      });
      await _storeTokenResponse(json);
      _lastError = null;
      _notify();
      return true;
    } catch (error) {
      _setError('Google sign-in failed: ${_describe(error)}');
      return false;
    }
  }

  Future<void> signOut() async {
    cancelRelayConnect();
    await cancelPickerSession();
    cancelDeviceSignIn();
    final credentials = _credentials;
    final token = credentials?.refreshToken ?? credentials?.accessToken;
    if (token != null) {
      try {
        await _client
            .post(googleRevokeEndpoint, body: {'token': token})
            .timeout(requestTimeout);
      } catch (error) {
        _log.info('Token revoke failed', error);
      }
    }
    if (credentials != null) await _forgetTokens(credentials);
    _notify();
  }

  Future<void> _forgetTokens(GooglePhotosCredentials credentials) async {
    if (credentials.viaRelay) {
      _credentials = _buildDefaultCredentials;
      await _clearStoredCredentials();
      return;
    }
    final signedOut = credentials.withoutTokens();
    _credentials = signedOut;
    if (_isBuildDefault(signedOut)) {
      await _clearStoredCredentials();
    } else {
      await _persistCredentials(signedOut);
    }
  }

  Future<void> resetOAuthConfiguration() async {
    await signOut();
    _credentials = _buildDefaultCredentials;
    await _clearStoredCredentials();
    _notify();
  }

  Future<PickerSessionState?> startPickerSession() async {
    await cancelPickerSession();
    try {
      final json = await _authorizedJson(
        'POST',
        Uri.parse('$googlePhotosPickerApiBase/sessions'),
        body: {
          'pickingConfig': {'maxItemCount': '$maxItemsPerSession'},
        },
      );
      return _beginPickerSession(
        json,
        statusMessage: 'Scan the code and pick photos on your phone',
      );
    } catch (error) {
      _setError('Could not start Google Photos picker: ${_describe(error)}');
      return null;
    }
  }

  PickerSessionState _beginPickerSession(
    Map<String, dynamic> json, {
    required String statusMessage,
  }) {
    final polling = json['pollingConfig'] as Map<String, dynamic>? ?? {};
    final session = PickerSessionState(
      id: json['id'] as String,
      pickerUri: Uri.parse(json['pickerUri'] as String),
      isPolling: true,
      statusMessage: statusMessage,
      pollInterval: _clampPollInterval(
        parseGoogleDuration(polling['pollInterval']),
      ),
      expiresAt: json['expireTime'] is String
          ? DateTime.tryParse(json['expireTime'] as String)
          : null,
    );
    _pickerSession = session;
    _pickerTimeoutAt = null;
    _slidePickerTimeout(parseGoogleDuration(polling['timeoutIn']));
    _lastError = null;
    _schedulePickerPoll();
    _notify();
    return session;
  }

  Future<bool> pollPickerSession() async {
    final session = _pickerSession;
    if (session == null || !session.isPolling || _pickerPollInFlight) {
      return false;
    }
    if (_pickerExpired(session)) {
      await _expirePickerSession(session);
      return false;
    }
    _pickerPollInFlight = true;
    var downloading = false;
    try {
      final json = await _authorizedJson(
        'GET',
        Uri.parse('$googlePhotosPickerApiBase/sessions/${session.id}'),
      );
      if (!_isActiveSession(session.id)) return false;
      if (json['mediaItemsSet'] != true) {
        await _refreshPendingPickerSession(session, json);
        return false;
      }
      _pickerPollTimer?.cancel();
      downloading = true;
      _updatePickerSession(
        session.copyWith(statusMessage: 'Downloading your photos...'),
      );
      final items = await _listPickedItems(session.id);
      final imported = await _downloadItems(items);
      await _finishPickerSession(
        session.copyWith(
          isPolling: false,
          isComplete: true,
          importedCount: imported,
          statusMessage: imported == 1
              ? 'Added 1 photo'
              : 'Added $imported photos',
        ),
      );
      return true;
    } catch (error) {
      if (!downloading && _isGoneSessionError(error)) {
        await _expirePickerSession(session);
        return false;
      }
      _log.warning('Picker poll failed', error);
      _lastError = 'Google Photos check failed: ${_describe(error)}';
      if (downloading) {
        await _finishPickerSession(
          session.copyWith(
            isPolling: false,
            isComplete: true,
            statusMessage: 'Could not download your photos. Try again.',
          ),
        );
      }
      _notify();
      return false;
    } finally {
      _pickerPollInFlight = false;
    }
  }

  Future<void> cancelPickerSession() async {
    final session = _pickerSession;
    _pickerPollTimer?.cancel();
    _pickerSession = null;
    if (session == null) return;
    if (!session.isComplete) await _deleteRemoteSession(session.id);
    _notify();
  }

  Future<int> importLocalFiles(List<File> files) async {
    await photosDirectory.create(recursive: true);
    var imported = 0;
    for (final file in files) {
      try {
        final bytes = await file.readAsBytes();
        final extension = imageExtensionFor(bytes);
        if (extension == null) {
          _lastError = 'Skipped ${p.basename(file.path)}: not a photo';
          continue;
        }
        final id = 'local-${sha256.convert(bytes).toString().substring(0, 24)}';
        if (_photos.any((photo) => photo.id == id)) continue;
        _photos.add(
          await _writePhoto(
            id: id,
            filename: p.basename(file.path),
            bytes: bytes,
            extension: extension,
            source: CachedPhotoSource.local,
          ),
        );
        imported++;
      } on FileSystemException catch (error) {
        _lastError = 'Could not import ${p.basename(file.path)}: $error';
      }
    }
    if (imported > 0) {
      _shuffleDeck.clear();
      await _enforceCacheCap();
      await _saveManifest();
    }
    _restartSlideTimer();
    _notify();
    return imported;
  }

  Future<bool> removePhoto(String id) async {
    final index = _photos.indexWhere((photo) => photo.id == id);
    if (index < 0) return false;
    final removed = _photos.removeAt(index);
    await _deleteFile(removed.localPath);
    _history.remove(id);
    _shuffleDeck.clear();
    if (index < _currentIndex || _currentIndex >= _photos.length) {
      _currentIndex = _photos.isEmpty ? 0 : max(0, _currentIndex - 1);
    }
    await _saveManifest();
    _restartSlideTimer();
    _notify();
    return true;
  }

  Future<void> clearCache() async {
    _photos = [];
    _currentIndex = 0;
    _history.clear();
    _shuffleDeck.clear();
    final directory = photosDirectory;
    if (await directory.exists()) await directory.delete(recursive: true);
    await _saveManifest();
    _restartSlideTimer();
    _notify();
  }

  void nextPhoto() {
    if (_photos.length < 2) return;
    _history.add(_photos[_currentIndex].id);
    if (_history.length > 50) _history.removeAt(0);
    _currentIndex = _nextIndex();
    _restartSlideTimer();
    _notify();
  }

  void previousPhoto() {
    if (_photos.length < 2) return;
    final previousIndex = _popHistoryIndex();
    _currentIndex =
        previousIndex ?? (_currentIndex - 1 + _photos.length) % _photos.length;
    _restartSlideTimer();
    _notify();
  }

  void togglePause() {
    _isPaused = !_isPaused;
    _restartSlideTimer();
    _notify();
  }

  void setShuffleEnabled(bool value) {
    if (_shuffleEnabled == value) return;
    _shuffleEnabled = value;
    _shuffleDeck.clear();
    _notify();
  }

  Future<void> setSlideIntervalSeconds(int seconds) async {
    final clamped = _clampInterval(seconds);
    if (_slideIntervalSeconds == clamped) return;
    _slideIntervalSeconds = clamped;
    await _preferences.setInt(photosIntervalPrefKey, clamped);
    _restartSlideTimer();
    _notify();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _slideTimer?.cancel();
    _devicePollTimer?.cancel();
    _pickerPollTimer?.cancel();
    _relayPollTimer?.cancel();
    if (_ownsClient) _client.close();
    super.dispose();
  }

  int _nextIndex() =>
      _shuffleEnabled ? _dealShuffledIndex() : _nextSequentialIndex();

  int _nextSequentialIndex() => (_currentIndex + 1) % _photos.length;

  int _dealShuffledIndex() {
    final index = _peekShuffledIndex();
    _shuffleDeck.removeAt(0);
    return index;
  }

  int _peekShuffledIndex() {
    _shuffleDeck.removeWhere((index) => index >= _photos.length);
    if (_shuffleDeck.isEmpty) _reshuffleDeck();
    return _shuffleDeck.first;
  }

  void _reshuffleDeck() {
    final deck = List<int>.generate(_photos.length, (index) => index);
    for (var i = deck.length - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final swap = deck[i];
      deck[i] = deck[j];
      deck[j] = swap;
    }
    if (deck.length >= 2 && deck.first == _currentIndex) {
      final other = 1 + _random.nextInt(deck.length - 1);
      deck[0] = deck[other];
      deck[other] = _currentIndex;
    }
    _shuffleDeck
      ..clear()
      ..addAll(deck);
  }

  int? _popHistoryIndex() {
    while (_history.isNotEmpty) {
      final id = _history.removeLast();
      final index = _photos.indexWhere((photo) => photo.id == id);
      if (index >= 0) return index;
    }
    return null;
  }

  void _restartSlideTimer() {
    _slideTimer?.cancel();
    _slideTimer = null;
    if (!autoAdvance || _disposed || _isPaused || _photos.length < 2) return;
    _slideTimer = Timer.periodic(
      Duration(seconds: _slideIntervalSeconds),
      (_) => _advanceFromTimer(),
    );
  }

  void _advanceFromTimer() {
    if (_photos.length < 2) return;
    _history.add(_photos[_currentIndex].id);
    if (_history.length > 50) _history.removeAt(0);
    _currentIndex = _nextIndex();
    _notify();
  }

  void _scheduleDevicePoll() {
    _devicePollTimer?.cancel();
    if (_disposed) return;
    final challenge = _deviceSignIn;
    if (!autoPoll || challenge == null) return;
    _devicePollTimer = Timer.periodic(challenge.interval, (_) {
      unawaited(pollDeviceSignIn());
    });
  }

  void _schedulePickerPoll() {
    _pickerPollTimer?.cancel();
    if (_disposed) return;
    final session = _pickerSession;
    if (!autoPoll || session == null) return;
    _pickerPollTimer = Timer.periodic(session.pollInterval, (_) {
      unawaited(pollPickerSession());
    });
  }

  void _endDeviceSignIn(String message) {
    _devicePollTimer?.cancel();
    _deviceSignIn = null;
    _setError(message);
  }

  bool _pickerExpired(PickerSessionState session) {
    final now = _clock();
    final expiresAt = session.expiresAt;
    if (expiresAt != null && !now.isBefore(expiresAt)) return true;
    final timeoutAt = _pickerTimeoutAt;
    return timeoutAt != null && !now.isBefore(timeoutAt);
  }

  void _slidePickerTimeout(Duration? timeout) {
    if (timeout == null || timeout <= Duration.zero) return;
    _pickerTimeoutAt = _clock().add(timeout);
  }

  Future<void> _refreshPendingPickerSession(
    PickerSessionState session,
    Map<String, dynamic> json,
  ) async {
    final polling = json['pollingConfig'] as Map<String, dynamic>? ?? {};
    final timeout = parseGoogleDuration(polling['timeoutIn']);
    final rawInterval = parseGoogleDuration(polling['pollInterval']);
    final expireTime = json['expireTime'];
    final refreshed = session.copyWith(
      pollInterval: rawInterval == null
          ? null
          : _clampPollInterval(rawInterval),
      expiresAt: expireTime is String ? DateTime.tryParse(expireTime) : null,
    );
    if (timeout != null && timeout <= Duration.zero) {
      await _expirePickerSession(refreshed);
      return;
    }
    _slidePickerTimeout(timeout);
    if (_pickerExpired(refreshed)) {
      await _expirePickerSession(refreshed);
      return;
    }
    final intervalChanged = refreshed.pollInterval != session.pollInterval;
    if (!intervalChanged && refreshed.expiresAt == session.expiresAt) return;
    _pickerSession = refreshed;
    if (intervalChanged) _schedulePickerPoll();
    _notify();
  }

  Future<void> _expirePickerSession(PickerSessionState session) =>
      _finishPickerSession(
        session.copyWith(
          isPolling: false,
          statusMessage: 'The picker session expired. Start again.',
        ),
      );

  bool _isGoneSessionError(Object error) =>
      error is GooglePhotosException &&
      (error.statusCode == HttpStatus.notFound ||
          error.statusCode == HttpStatus.gone);

  bool _isActiveSession(String sessionId) => _pickerSession?.id == sessionId;

  void _updatePickerSession(PickerSessionState session) {
    if (!_isActiveSession(session.id)) return;
    _pickerSession = session;
    _notify();
  }

  Future<void> _finishPickerSession(PickerSessionState session) async {
    if (!_isActiveSession(session.id)) return;
    _pickerPollTimer?.cancel();
    _pickerSession = session;
    await _deleteRemoteSession(session.id);
    _notify();
  }

  Future<void> _deleteRemoteSession(String id) async {
    try {
      await _authorizedSend(
        'DELETE',
        Uri.parse('$googlePhotosPickerApiBase/sessions/$id'),
      );
    } catch (error) {
      _log.info('Picker session cleanup failed', error);
    }
  }

  Future<List<PickedMediaItem>> _listPickedItems(String sessionId) async {
    final items = <PickedMediaItem>[];
    String? pageToken;
    do {
      final uri = Uri.parse('$googlePhotosPickerApiBase/mediaItems').replace(
        queryParameters: {
          'sessionId': sessionId,
          'pageSize': '100',
          'pageToken': ?pageToken,
        },
      );
      final json = await _authorizedJson('GET', uri);
      for (final raw in (json['mediaItems'] as List? ?? const [])) {
        if (raw is! Map<String, dynamic>) continue;
        final item = PickedMediaItem.tryParse(raw);
        if (item != null && item.isPhoto) items.add(item);
      }
      final next = json['nextPageToken'];
      pageToken = next is String && next.isNotEmpty ? next : null;
    } while (pageToken != null);
    return items;
  }

  Future<int> _downloadItems(List<PickedMediaItem> items) async {
    await photosDirectory.create(recursive: true);
    var imported = 0;
    for (final item in items) {
      if (_photos.any((photo) => photo.id == item.id)) continue;
      try {
        final response = await _authorizedSend(
          'GET',
          Uri.parse('${item.baseUrl}$photoDownloadSizeSuffix'),
        );
        final bytes = response.bodyBytes;
        final extension = imageExtensionFor(bytes);
        if (extension == null) {
          _log.warning('Skipping ${item.id}: response is not an image');
          continue;
        }
        _photos.add(
          await _writePhoto(
            id: item.id,
            filename: item.filename,
            bytes: bytes,
            extension: extension,
            source: CachedPhotoSource.googlePhotos,
          ),
        );
        imported++;
      } catch (error) {
        _log.warning('Photo download failed for ${item.id}', error);
        _lastError = 'Some photos could not be downloaded';
      }
    }
    if (imported > 0) {
      _shuffleDeck.clear();
      await _enforceCacheCap();
      await _saveManifest();
    }
    _restartSlideTimer();
    return imported;
  }

  Future<void> _enforceCacheCap() async {
    if (_photos.length <= maxCachedPhotos && totalCacheBytes <= maxCacheBytes) {
      return;
    }
    final currentId = currentPhoto?.id;
    final byAge = [..._photos]..sort((a, b) => a.addedAt.compareTo(b.addedAt));
    var count = _photos.length;
    var bytes = totalCacheBytes;
    final evicted = <String>{};
    for (final photo in byAge) {
      if (count <= maxCachedPhotos && bytes <= maxCacheBytes) break;
      if (count <= 1) break;
      evicted.add(photo.id);
      count--;
      bytes -= photo.bytes;
      await _deleteFile(photo.localPath);
    }
    if (evicted.isEmpty) return;
    _photos = _photos.where((photo) => !evicted.contains(photo.id)).toList();
    _history.removeWhere(evicted.contains);
    _shuffleDeck.clear();
    final keptIndex = _photos.indexWhere((photo) => photo.id == currentId);
    _currentIndex = keptIndex < 0 ? 0 : keptIndex;
  }

  Future<CachedPhoto> _writePhoto({
    required String id,
    required String filename,
    required Uint8List bytes,
    required String extension,
    required CachedPhotoSource source,
  }) async {
    final file = File(
      p.join(photosDirectory.path, '${_safeFileStem(id)}.$extension'),
    );
    await file.writeAsBytes(bytes, flush: true);
    return CachedPhoto(
      id: id,
      localPath: file.path,
      filename: filename,
      addedAt: _clock(),
      bytes: bytes.length,
      source: source,
    );
  }

  Future<List<CachedPhoto>> _loadManifest() async {
    final file = manifestFile;
    if (!await file.exists()) return [];
    try {
      final json = jsonDecode(await file.readAsString());
      final entries = json is Map<String, dynamic> ? json['photos'] : null;
      if (entries is! List) return [];
      final photos = <CachedPhoto>[];
      for (final entry in entries) {
        try {
          final photo = CachedPhoto.fromManifestJson(
            entry as Map<String, dynamic>,
            photosDirectory: photosDirectory.path,
          );
          if (await File(photo.localPath).exists()) photos.add(photo);
        } catch (error) {
          _log.warning('Skipping unreadable photo manifest entry', error);
        }
      }
      return photos;
    } catch (error) {
      _log.warning('Photo manifest is unreadable; starting empty', error);
      return [];
    }
  }

  Future<void> _saveManifest() async {
    await cacheRoot.create(recursive: true);
    final tmp = File('${manifestFile.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'version': 1,
        'photos': _photos.map((photo) => photo.toManifestJson()).toList(),
      }),
      flush: true,
    );
    await tmp.rename(manifestFile.path);
  }

  Future<void> _deleteFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (error) {
      _log.warning('Could not delete cached photo $path', error);
    }
  }

  Future<void> _storeTokenResponse(Map<String, dynamic> json) => _storeTokens(
    accessToken: json['access_token'],
    refreshToken: json['refresh_token'],
    expiresIn: json['expires_in'],
  );

  Future<void> _storeTokens({
    required Object? accessToken,
    required Object? refreshToken,
    required Object? expiresIn,
  }) async {
    if (accessToken is! String || accessToken.isEmpty) {
      throw const GooglePhotosException('Token response had no access token');
    }
    final seconds = expiresIn is num ? expiresIn.toInt() : 3600;
    _credentials = _credentials!.withTokens(
      accessToken: accessToken,
      refreshToken: refreshToken is String ? refreshToken : null,
      tokenExpiry: _clock().add(Duration(seconds: seconds)),
    );
    await _persistCredentials(_credentials!);
    _notify();
  }

  Future<void> _persistCredentials(GooglePhotosCredentials credentials) async {
    try {
      await _tokenStore.write(credentials);
    } catch (error) {
      _log.warning('Could not save Google Photos credentials', error);
    }
  }

  Future<void> _clearStoredCredentials() async {
    try {
      await _tokenStore.clear();
    } catch (error) {
      _log.warning('Could not clear Google Photos credentials', error);
    }
  }

  Future<String> _validAccessToken({bool forceRefresh = false}) async {
    final credentials = _credentials;
    if (credentials == null || !credentials.hasTokens) {
      throw const GooglePhotosException('Sign in to Google Photos first');
    }
    final expiry = credentials.tokenExpiry;
    final fresh =
        credentials.accessToken != null &&
        expiry != null &&
        expiry.isAfter(_clock().add(const Duration(seconds: 60)));
    if (fresh && !forceRefresh) return credentials.accessToken!;
    final refreshToken = credentials.refreshToken;
    if (refreshToken == null) {
      throw const GooglePhotosException(
        'Google sign-in expired. Sign in again.',
      );
    }
    if (credentials.viaRelay) {
      await _refreshViaRelay(refreshToken);
      return _credentials!.accessToken!;
    }
    final Map<String, dynamic> json;
    try {
      json = await _postForm(googleTokenEndpoint, {
        'client_id': credentials.clientId,
        if (credentials.clientSecret != null)
          'client_secret': credentials.clientSecret!,
        'refresh_token': refreshToken,
        'grant_type': 'refresh_token',
      });
    } on GooglePhotosException catch (error) {
      if (error.errorCode != 'invalid_grant') rethrow;
      await _dropRevokedTokens();
      throw const GooglePhotosException(
        'Google sign-in expired. Sign in again.',
      );
    }
    await _storeTokenResponse(json);
    return _credentials!.accessToken!;
  }

  Future<void> _refreshViaRelay(String refreshToken) async {
    if (!hasRelayConfig) {
      await _dropRevokedTokens();
      throw const GooglePhotosException(
        'Google sign-in expired. Connect again.',
      );
    }
    final response = await _client
        .post(
          _relayUri('/refresh'),
          headers: const {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          body: jsonEncode({'refreshToken': refreshToken}),
        )
        .timeout(requestTimeout);
    final json = _decodeObject(response.body);
    if (response.statusCode == HttpStatus.unauthorized &&
        json['error'] == 'invalid_grant') {
      await _dropRevokedTokens();
      throw const GooglePhotosException(
        'Google sign-in expired. Connect again.',
      );
    }
    if (response.statusCode != 200) {
      throw GooglePhotosException(
        'Token refresh failed (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    await _storeTokens(
      accessToken: json['accessToken'],
      refreshToken: null,
      expiresIn: json['expiresIn'],
    );
  }

  Future<void> _dropRevokedTokens() async {
    final credentials = _credentials;
    if (credentials == null) return;
    await _forgetTokens(credentials);
    _notify();
  }

  Future<http.Response> _authorizedSend(
    String method,
    Uri uri, {
    Object? body,
  }) async {
    var response = await _sendWithToken(
      method,
      uri,
      await _validAccessToken(),
      body,
    );
    if (response.statusCode == HttpStatus.unauthorized &&
        _credentials?.refreshToken != null) {
      response = await _sendWithToken(
        method,
        uri,
        await _validAccessToken(forceRefresh: true),
        body,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GooglePhotosException(
        '$method ${uri.path} returned HTTP ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    return response;
  }

  Future<http.Response> _sendWithToken(
    String method,
    Uri uri,
    String token,
    Object? body,
  ) async {
    if (!isTrustedGoogleUri(uri)) {
      throw GooglePhotosException(
        'Refusing to send credentials to ${uri.host}',
      );
    }
    final request = http.Request(method, uri)
      ..headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final streamed = await _client.send(request).timeout(requestTimeout);
    return http.Response.fromStream(streamed).timeout(requestTimeout);
  }

  Future<Map<String, dynamic>> _authorizedJson(
    String method,
    Uri uri, {
    Object? body,
  }) async {
    final response = await _authorizedSend(method, uri, body: body);
    return _decodeObject(response.body);
  }

  Future<Map<String, dynamic>> _postForm(
    Uri uri,
    Map<String, String> fields,
  ) async {
    final response = await _client
        .post(uri, body: fields)
        .timeout(requestTimeout);
    final json = _decodeObject(response.body);
    if (response.statusCode != 200) {
      final errorCode = json['error'];
      throw GooglePhotosException(
        '${json['error_description'] ?? errorCode ?? 'HTTP ${response.statusCode}'}',
        statusCode: response.statusCode,
        errorCode: errorCode is String ? errorCode : null,
      );
    }
    return json;
  }

  Map<String, dynamic> _decodeObject(String body) {
    if (body.isEmpty) return {};
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : {};
    } on FormatException {
      return {};
    }
  }

  String _randomUrlSafe(int byteCount) {
    final secure = Random.secure();
    final bytes = List<int>.generate(byteCount, (_) => secure.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  void _setError(String message) {
    _lastError = message;
    _notify();
  }

  String _describe(Object error) =>
      error is GooglePhotosException ? error.message : '$error';

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}

int _clampInterval(int seconds) =>
    seconds.clamp(minSlideIntervalSeconds, maxSlideIntervalSeconds);

Duration _clampPollInterval(Duration? interval) {
  if (interval == null) return const Duration(seconds: 5);
  if (interval < const Duration(seconds: 2)) return const Duration(seconds: 2);
  if (interval > const Duration(seconds: 30)) {
    return const Duration(seconds: 30);
  }
  return interval;
}

Duration? parseGoogleDuration(Object? value) {
  if (value is! String || !value.endsWith('s')) return null;
  final seconds = double.tryParse(value.substring(0, value.length - 1));
  if (seconds == null) return null;
  return Duration(milliseconds: (seconds * 1000).round());
}

String? imageExtensionFor(List<int> bytes) {
  bool startsWith(List<int> prefix, [int offset = 0]) {
    if (bytes.length < offset + prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[offset + i] != prefix[i]) return false;
    }
    return true;
  }

  if (startsWith(const [0xFF, 0xD8, 0xFF])) return 'jpg';
  if (startsWith(const [0x89, 0x50, 0x4E, 0x47])) return 'png';
  if (startsWith(const [0x47, 0x49, 0x46, 0x38])) return 'gif';
  if (startsWith(const [0x52, 0x49, 0x46, 0x46]) &&
      startsWith(const [0x57, 0x45, 0x42, 0x50], 8)) {
    return 'webp';
  }
  if (startsWith(const [0x66, 0x74, 0x79, 0x70], 4) && bytes.length >= 12) {
    final brand = String.fromCharCodes(bytes.sublist(8, 12));
    if (_heifMajorBrands.contains(brand)) return 'heic';
  }
  return null;
}

bool isTrustedGoogleUri(Uri uri) {
  if (uri.scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return _trustedGoogleHostSuffixes.any(host.endsWith);
}

String _safeFileStem(String id) {
  final cleaned = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  if (cleaned == id && cleaned.length <= 80) return cleaned;
  final digest = sha256.convert(utf8.encode(id)).toString().substring(0, 16);
  final prefix = cleaned.length <= 40 ? cleaned : cleaned.substring(0, 40);
  return '${prefix}_$digest';
}
