import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

final List<int> _jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 74, 70, 73, 70, 1];
final List<int> _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1];

class _FakeGoogle {
  final List<http.Request> requests = [];
  final List<String> devicePollResponses = [];
  bool mediaItemsSet = false;
  bool rejectNextPickerCallWith401 = false;
  String expireTime = '2026-12-20T10:00:00Z';
  String pollInterval = '3s';
  String timeoutIn = '1800s';
  int? sessionGetStatus;
  int tokenCounter = 0;
  bool invalidGrantOnRefresh = false;
  bool failMediaItems = false;
  Completer<void>? holdMediaItems;
  Completer<void>? holdDevicePoll;
  String baseUrlPrefix = 'https://lh3.googleusercontent.com/pp/';
  final List<http.Response Function()> relayClaimResponses = [];
  Completer<void>? holdRelayClaim;
  bool relayRefreshInvalidGrant = false;
  int relayRefreshCounter = 0;

  List<http.Request> requestsTo(String pathFragment) =>
      requests.where((r) => r.url.toString().contains(pathFragment)).toList();

  MockClient client() => MockClient((request) async {
    requests.add(request);
    final url = request.url;
    if (url.toString() == 'https://oauth2.googleapis.com/device/code') {
      return _json({
        'device_code': 'dev-123',
        'user_code': 'ABCD-EFGH',
        'verification_url': 'https://www.google.com/device',
        'expires_in': 1800,
        'interval': 5,
      });
    }
    if (url.toString() == 'https://oauth2.googleapis.com/token') {
      if (request.bodyFields['grant_type'] ==
          'urn:ietf:params:oauth:grant-type:device_code') {
        await holdDevicePoll?.future;
      }
      return _token(request);
    }
    if (url.toString() == 'https://oauth2.googleapis.com/revoke') {
      return http.Response('', 200);
    }
    if (url.host == 'relay.test') return _relay(request);
    if (url.host == 'photospicker.googleapis.com') return _picker(request);
    if (url.host == 'lh3.googleusercontent.com') return _download(request);
    return http.Response('not found', 404);
  });

  Future<http.Response> _relay(http.Request request) async {
    final path = request.url.path;
    if (request.method == 'POST' && path == '/session') {
      return _json({
        'sessionId': 'a' * 64,
        'claimSecret': 'b' * 64,
        'qrUrl': 'https://relay.test/start?s=${'a' * 64}',
        'pollIntervalSeconds': 2,
        'expiresInSeconds': 600,
      });
    }
    if (request.method == 'POST' && path == '/claim') {
      await holdRelayClaim?.future;
      if (relayClaimResponses.isEmpty) {
        return _json({'status': 'pending'}, status: 202);
      }
      return relayClaimResponses.removeAt(0)();
    }
    if (request.method == 'POST' && path == '/refresh') {
      if (relayRefreshInvalidGrant) {
        return _json({'error': 'invalid_grant'}, status: 401);
      }
      relayRefreshCounter++;
      return _json({
        'accessToken': 'relay-refreshed-$relayRefreshCounter',
        'expiresIn': 3599,
      });
    }
    return _json({'error': 'Not found'}, status: 404);
  }

  http.Response relayReady() => _json({
    'status': 'ready',
    'accessToken': 'relay-access',
    'refreshToken': 'relay-refresh',
    'expiresIn': 3599,
    'pickerSession': _session(),
  });

  http.Response _token(http.Request request) {
    final grant = request.bodyFields['grant_type'];
    if (grant == 'refresh_token' && invalidGrantOnRefresh) {
      return _json({
        'error': 'invalid_grant',
        'error_description': 'Token has been expired or revoked.',
      }, status: 400);
    }
    if (grant == 'urn:ietf:params:oauth:grant-type:device_code') {
      final next = devicePollResponses.isEmpty
          ? 'approve'
          : devicePollResponses.removeAt(0);
      if (next != 'approve') {
        return _json({'error': next}, status: next == 'slow_down' ? 403 : 428);
      }
    }
    tokenCounter++;
    return _json({
      'access_token': 'access-$tokenCounter',
      'expires_in': 3599,
      if (grant != 'refresh_token') 'refresh_token': 'refresh-1',
      'token_type': 'Bearer',
      'scope': googlePhotosPickerScope,
    });
  }

  Future<http.Response> _picker(http.Request request) async {
    if (rejectNextPickerCallWith401) {
      rejectNextPickerCallWith401 = false;
      return http.Response('{"error":{"code":401}}', 401);
    }
    final path = request.url.path;
    if (request.method == 'POST' && path == '/v1/sessions') {
      return _json(_session());
    }
    if (request.method == 'GET' && path == '/v1/sessions/sess-1') {
      final status = sessionGetStatus;
      if (status != null) return _json({'error': {}}, status: status);
      return _json(_session());
    }
    if (request.method == 'DELETE' && path == '/v1/sessions/sess-1') {
      return http.Response('{}', 200);
    }
    if (request.method == 'GET' && path == '/v1/mediaItems') {
      await holdMediaItems?.future;
      if (failMediaItems) return http.Response('{"error":{}}', 500);
      final token = request.url.queryParameters['pageToken'];
      return token == null
          ? _json({
              'mediaItems': [
                _item('photo-a', 'a.jpg'),
                _item('video-b', 'b.mp4', type: 'VIDEO', mime: 'video/mp4'),
              ],
              'nextPageToken': 'page-2',
            })
          : _json({
              'mediaItems': [
                _item('photo-c', 'c.png', mime: 'image/png'),
                _item('photo-bad', 'bad.jpg'),
              ],
            });
    }
    return http.Response('unexpected', 400);
  }

  http.Response _download(http.Request request) {
    final path = request.url.path;
    if (path.contains('photo-bad')) {
      return http.Response.bytes(utf8.encode('<html>nope</html>'), 200);
    }
    if (path.contains('photo-c')) return http.Response.bytes(_png, 200);
    return http.Response.bytes(_jpeg, 200);
  }

  Map<String, dynamic> _session() => {
    'id': 'sess-1',
    'pickerUri': 'https://photos.google.com/picker/sess-1',
    'pollingConfig': {'pollInterval': pollInterval, 'timeoutIn': timeoutIn},
    'expireTime': expireTime,
    'mediaItemsSet': mediaItemsSet,
  };

  Map<String, dynamic> _item(
    String id,
    String filename, {
    String type = 'PHOTO',
    String mime = 'image/jpeg',
  }) => {
    'id': id,
    'createTime': '2026-06-01T12:00:00Z',
    'type': type,
    'mediaFile': {
      'baseUrl': '$baseUrlPrefix$id',
      'mimeType': mime,
      'filename': filename,
    },
  };

  http.Response _json(Object body, {int status = 200}) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  late Directory tempDir;
  late _FakeGoogle google;
  late SharedPreferences prefs;
  var now = DateTime.utc(2026, 12, 20, 9);

  setUp(() async {
    now = DateTime.utc(2026, 12, 20, 9);
    tempDir = await Directory.systemTemp.createTemp('photos_test_');
    google = _FakeGoogle();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  GooglePhotosPickerService build({
    bool autoAdvance = false,
    Random? random,
    http.Client? client,
    GooglePhotosTokenStore? tokenStore,
    int maxCachedPhotos = defaultMaxCachedPhotos,
    int maxCacheBytes = defaultMaxCacheBytes,
    String defaultClientId = '',
    String defaultClientSecret = '',
    String defaultRelayBaseUrl = '',
  }) {
    final service = GooglePhotosPickerService(
      preferences: prefs,
      cacheRoot: tempDir,
      client: client ?? google.client(),
      tokenStore: tokenStore,
      clock: () => now,
      random: random,
      autoPoll: false,
      autoAdvance: autoAdvance,
      maxCachedPhotos: maxCachedPhotos,
      maxCacheBytes: maxCacheBytes,
      defaultClientId: defaultClientId,
      defaultClientSecret: defaultClientSecret,
      defaultRelayBaseUrl: defaultRelayBaseUrl,
    );
    addTearDown(service.dispose);
    return service;
  }

  Future<void> storeSignedIn({DateTime? expiry}) =>
      SharedPreferencesGooglePhotosTokenStore(prefs).write(
        GooglePhotosCredentials(
          clientId: 'client-1.apps.googleusercontent.com',
          clientSecret: 'shh',
          accessToken: 'access-0',
          refreshToken: 'refresh-1',
          tokenExpiry: expiry ?? now.add(const Duration(hours: 1)),
        ),
      );

  Future<List<File>> writeLocalFiles(int count) async {
    final sourceDir = await Directory(p.join(tempDir.path, 'source'))
        .create(recursive: true);
    return [
      for (var i = 0; i < count; i++)
        await File(p.join(sourceDir.path, 'local_$i.jpg'))
            .writeAsBytes([..._jpeg, i]),
    ];
  }

  group('device sign-in', () {
    test('the device QR pre-fills the user code', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.signOut();
      final challenge = await service.startDeviceSignIn();
      expect(
        challenge!.verificationUrl.toString(),
        'https://www.google.com/device',
      );
      expect(
        challenge.verificationUriComplete.toString(),
        'https://www.google.com/device?user_code=ABCD-EFGH',
      );
      expect(
        challenge.verificationUriComplete.queryParameters['user_code'],
        'ABCD-EFGH',
      );
      expect(
        challenge
            .withInterval(const Duration(seconds: 10))
            .verificationUriComplete,
        challenge.verificationUriComplete,
      );
    });

    test('withUserCode keeps existing queries and codes', () {
      expect(
        DeviceSignInChallenge.withUserCode(
          Uri.parse('https://example.com/device?hl=en'),
          'AB CD',
        ).toString(),
        'https://example.com/device?hl=en&user_code=AB+CD',
      );
      expect(
        DeviceSignInChallenge.withUserCode(
          Uri.parse('https://example.com/device?user_code=XYZ'),
          'ABCD',
        ).toString(),
        'https://example.com/device?user_code=XYZ',
      );
    });

    test('device flow handles pending, slow_down and approval', () async {
      final service = build();
      await service.initialize();
      expect(service.isSignedIn, isFalse);
      expect(await service.startDeviceSignIn(), isNull);
      expect(service.lastError, contains('client ID'));

      await service.configureOAuth(
        clientId: ' client-1.apps.googleusercontent.com ',
        clientSecret: 'shh',
      );
      final challenge = await service.startDeviceSignIn();
      expect(challenge!.userCode, 'ABCD-EFGH');
      expect(
        challenge.verificationUrl,
        Uri.parse('https://www.google.com/device'),
      );
      final deviceRequest = google.requestsTo('device/code').single;
      expect(deviceRequest.bodyFields, {
        'client_id': 'client-1.apps.googleusercontent.com',
        'scope': googlePhotosPickerScope,
      });

      google.devicePollResponses.addAll(['authorization_pending', 'slow_down']);
      expect(await service.pollDeviceSignIn(), DeviceSignInStatus.pending);
      expect(await service.pollDeviceSignIn(), DeviceSignInStatus.slowDown);
      expect(
        service.pendingDeviceSignIn!.interval,
        const Duration(seconds: 10),
      );
      expect(await service.pollDeviceSignIn(), DeviceSignInStatus.approved);

      final tokenRequest = google
          .requestsTo('oauth2.googleapis.com/token')
          .last;
      expect(tokenRequest.bodyFields['device_code'], 'dev-123');
      expect(tokenRequest.bodyFields['client_secret'], 'shh');
      expect(service.isSignedIn, isTrue);
      expect(service.pendingDeviceSignIn, isNull);

      final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
          .read();
      expect(stored!.accessToken, 'access-1');
      expect(stored.refreshToken, 'refresh-1');
      expect(stored.tokenExpiry, now.add(const Duration(seconds: 3599)));
    });

    test('declined and expired device sign-ins end the challenge', () async {
      final service = build();
      await service.initialize();
      await service.configureOAuth(clientId: 'client-1');
      await service.startDeviceSignIn();
      google.devicePollResponses.add('access_denied');
      expect(await service.pollDeviceSignIn(), DeviceSignInStatus.denied);
      expect(service.pendingDeviceSignIn, isNull);
      expect(service.lastError, contains('declined'));

      await service.startDeviceSignIn();
      now = now.add(const Duration(hours: 1));
      expect(await service.pollDeviceSignIn(), DeviceSignInStatus.expired);
      expect(service.isSignedIn, isFalse);
    });

    test('changing the client ID drops tokens from the old client', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      expect(service.isSignedIn, isTrue);
      await service.configureOAuth(
        clientId: 'client-1.apps.googleusercontent.com',
      );
      expect(service.isSignedIn, isTrue);
      await service.configureOAuth(clientId: 'other-client');
      expect(service.isSignedIn, isFalse);
    });

    test('PKCE request uses S256 and exchanges the code', () async {
      final service = build();
      await service.initialize();
      await service.configureOAuth(clientId: 'client-1');
      final redirect = Uri.parse('http://127.0.0.1:53111/callback');
      final request = service.buildPkceAuthorizationRequest(redirect);
      final query = request.authorizationUrl.queryParameters;
      expect(query['code_challenge_method'], 'S256');
      expect(query['scope'], googlePhotosPickerScope);
      expect(query['redirect_uri'], redirect.toString());
      expect(request.codeVerifier.length, greaterThanOrEqualTo(43));

      expect(
        await service.completePkceSignIn(
          request: request,
          code: 'auth-code',
          state: 'forged',
        ),
        isFalse,
      );
      expect(
        await service.completePkceSignIn(
          request: request,
          code: 'auth-code',
          state: request.state,
        ),
        isTrue,
      );
      final exchange = google.requestsTo('oauth2.googleapis.com/token').single;
      expect(exchange.bodyFields['code_verifier'], request.codeVerifier);
      expect(exchange.bodyFields['grant_type'], 'authorization_code');
      expect(service.isSignedIn, isTrue);
    });

    test('signOut revokes the token and keeps the client config', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.signOut();
      final revoke = google.requestsTo('revoke').single;
      expect(revoke.bodyFields['token'], 'refresh-1');
      expect(service.isSignedIn, isFalse);
      expect(service.clientId, 'client-1.apps.googleusercontent.com');
      final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
          .read();
      expect(stored!.accessToken, isNull);
      expect(stored.refreshToken, isNull);
    });

    test('resetOAuthConfiguration signs out and clears the client', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.resetOAuthConfiguration();
      expect(google.requestsTo('revoke'), hasLength(1));
      expect(service.isConfigured, isFalse);
      expect(service.isSignedIn, isFalse);
      expect(service.clientId, isNull);
      expect(
        await SharedPreferencesGooglePhotosTokenStore(prefs).read(),
        isNull,
      );
      expect(prefs.getString(googlePhotosCredentialsKey), isNull);
    });

    test(
      'invalid_grant on refresh clears tokens and asks to sign in',
      () async {
        await storeSignedIn(expiry: now.subtract(const Duration(minutes: 1)));
        google.invalidGrantOnRefresh = true;
        final service = build();
        await service.initialize();
        expect(service.isSignedIn, isTrue);
        expect(await service.startPickerSession(), isNull);
        expect(service.isSignedIn, isFalse);
        expect(service.isConfigured, isTrue);
        expect(service.lastError, contains('Sign in again'));
        final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
            .read();
        expect(stored!.clientId, 'client-1.apps.googleusercontent.com');
        expect(stored.accessToken, isNull);
        expect(stored.refreshToken, isNull);
      },
    );

    test('a failing token store still loads the photo cache', () async {
      final seeded = build();
      await seeded.initialize();
      await seeded.importLocalFiles(await writeLocalFiles(2));

      final service = build(tokenStore: _ThrowingTokenStore());
      await service.initialize();
      expect(service.isConfigured, isFalse);
      expect(service.cachedPhotos, hasLength(2));
    });
  });

  group('token store failures', () {
    test('a throwing write or clear never wedges state or the UI', () async {
      final store = _FailingWriteTokenStore(
        GooglePhotosCredentials(
          clientId: 'client-1.apps.googleusercontent.com',
          accessToken: 'access-0',
          refreshToken: 'refresh-1',
          tokenExpiry: now.add(const Duration(hours: 1)),
        ),
      );
      final service = build(
        tokenStore: store,
        defaultClientId: 'default.apps.googleusercontent.com',
      );
      await service.initialize();
      var notifications = 0;
      service.addListener(() => notifications++);

      await service.signOut();
      expect(service.isSignedIn, isFalse);
      expect(service.clientId, 'client-1.apps.googleusercontent.com');
      expect(store.writeAttempts, 1);
      final afterSignOut = notifications;
      expect(afterSignOut, greaterThan(0));

      await service.configureOAuth(clientId: 'client-2');
      expect(service.clientId, 'client-2');
      expect(notifications, greaterThan(afterSignOut));

      await service.startDeviceSignIn();
      expect(await service.pollDeviceSignIn(), DeviceSignInStatus.approved);
      expect(service.isSignedIn, isTrue);
      expect(service.pendingDeviceSignIn, isNull);

      final beforeReset = notifications;
      await service.resetOAuthConfiguration();
      expect(service.clientId, 'default.apps.googleusercontent.com');
      expect(service.isSignedIn, isFalse);
      expect(store.clearAttempts, greaterThan(0));
      expect(notifications, greaterThan(beforeReset));
    });
  });

  group('in-flight device sign-in poll', () {
    late Completer<void> releaseToken;

    setUp(() {
      releaseToken = Completer<void>();
      google.holdDevicePoll = releaseToken;
    });

    test('cancelling mid-poll does not persist late tokens', () async {
      final service = build();
      await service.initialize();
      await service.configureOAuth(clientId: 'client-1');
      await service.startDeviceSignIn();

      final poll = service.pollDeviceSignIn();
      await Future<void>.delayed(Duration.zero);
      service.cancelDeviceSignIn();
      releaseToken.complete();

      expect(await poll, DeviceSignInStatus.idle);
      expect(service.isSignedIn, isFalse);
      expect(service.lastError, isNull);
      final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
          .read();
      expect(stored!.clientId, 'client-1');
      expect(stored.accessToken, isNull);
    });

    test('resetting mid-poll does not attach tokens to new client', () async {
      final service = build(
        defaultClientId: 'default.apps.googleusercontent.com',
      );
      await service.initialize();
      await service.configureOAuth(clientId: 'client-1');
      await service.startDeviceSignIn();

      final poll = service.pollDeviceSignIn();
      await Future<void>.delayed(Duration.zero);
      await service.resetOAuthConfiguration();
      releaseToken.complete();

      expect(await poll, DeviceSignInStatus.idle);
      expect(service.clientId, 'default.apps.googleusercontent.com');
      expect(service.isSignedIn, isFalse);
      expect(prefs.getString(googlePhotosCredentialsKey), isNull);
    });
  });

  group('build-time OAuth defaults', () {
    const buildId = 'build-default.apps.googleusercontent.com';

    test('without a build default nothing is configured', () async {
      final service = build();
      await service.initialize();
      expect(service.hasBuildDefaultOAuthConfig, isFalse);
      expect(service.hasCustomOAuthOverride, isFalse);
      expect(service.isConfigured, isFalse);
      expect(service.clientId, isNull);
    });

    test('a build default configures the client out of the box', () async {
      final service = build(
        defaultClientId: buildId,
        defaultClientSecret: 'build-secret',
      );
      await service.initialize();
      expect(service.hasBuildDefaultOAuthConfig, isTrue);
      expect(service.hasCustomOAuthOverride, isFalse);
      expect(service.isConfigured, isTrue);
      expect(service.clientId, buildId);

      await service.startDeviceSignIn();
      expect(
        google.requestsTo('device/code').single.bodyFields['client_id'],
        buildId,
      );
      await service.pollDeviceSignIn();
      final poll = google
          .requestsTo('oauth2.googleapis.com/token')
          .single
          .bodyFields;
      expect(poll['client_id'], buildId);
      expect(poll['client_secret'], 'build-secret');
      expect(service.isSignedIn, isTrue);
      expect(service.hasCustomOAuthOverride, isFalse);
    });

    test('a blank build default counts as unconfigured', () async {
      final service = build(defaultClientId: '   ');
      await service.initialize();
      expect(service.hasBuildDefaultOAuthConfig, isFalse);
      expect(service.isConfigured, isFalse);
    });

    test('a saved user client overrides the build default', () async {
      await storeSignedIn();
      final service = build(defaultClientId: buildId);
      await service.initialize();
      expect(service.hasBuildDefaultOAuthConfig, isTrue);
      expect(service.hasCustomOAuthOverride, isTrue);
      expect(service.clientId, 'client-1.apps.googleusercontent.com');
    });

    test('configureOAuth during a session becomes the override', () async {
      final service = build(defaultClientId: buildId);
      await service.initialize();
      await service.configureOAuth(
        clientId: 'custom.apps.googleusercontent.com',
        clientSecret: 'mine',
      );
      expect(service.hasCustomOAuthOverride, isTrue);
      expect(service.clientId, 'custom.apps.googleusercontent.com');
      final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
          .read();
      expect(stored!.clientId, 'custom.apps.googleusercontent.com');
    });

    test('reset clears the override and falls back to the default', () async {
      await storeSignedIn();
      final service = build(defaultClientId: buildId);
      await service.initialize();
      await service.resetOAuthConfiguration();
      expect(google.requestsTo('revoke'), hasLength(1));
      expect(service.isSignedIn, isFalse);
      expect(service.isConfigured, isTrue);
      expect(service.hasCustomOAuthOverride, isFalse);
      expect(service.clientId, buildId);
      expect(prefs.getString(googlePhotosCredentialsKey), isNull);
    });

    test(
      'signing out of the build default leaves no stored override',
      () async {
        final service = build(defaultClientId: buildId);
        await service.initialize();
        await service.startDeviceSignIn();
        await service.pollDeviceSignIn();
        expect(prefs.getString(googlePhotosCredentialsKey), isNotNull);

        await service.signOut();
        expect(service.isSignedIn, isFalse);
        expect(service.clientId, buildId);
        expect(prefs.getString(googlePhotosCredentialsKey), isNull);
      },
    );

    test('a failing token store falls back to the build default', () async {
      final service = build(
        tokenStore: _ThrowingTokenStore(),
        defaultClientId: buildId,
      );
      await service.initialize();
      expect(service.isConfigured, isTrue);
      expect(service.clientId, buildId);
    });
  });

  group('picker session', () {
    test('full flow: create, poll, page, download, cache, clean up', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();

      final session = await service.startPickerSession();
      expect(session!.id, 'sess-1');
      expect(session.pickerUri.toString(), contains('picker/sess-1'));
      expect(session.pollInterval, const Duration(seconds: 3));
      expect(service.activePickerSession!.isPolling, isTrue);
      final create = google.requestsTo('/v1/sessions').single;
      expect(create.method, 'POST');
      expect(create.headers['Authorization'], 'Bearer access-0');
      expect(jsonDecode(create.body), {
        'pickingConfig': {'maxItemCount': '200'},
      });

      expect(await service.pollPickerSession(), isFalse);
      expect(service.cachedPhotos, isEmpty);

      google.mediaItemsSet = true;
      expect(await service.pollPickerSession(), isTrue);

      final pages = google.requestsTo('/v1/mediaItems');
      expect(pages, hasLength(2));
      expect(pages.first.url.queryParameters, {
        'sessionId': 'sess-1',
        'pageSize': '100',
      });
      expect(pages.last.url.queryParameters['pageToken'], 'page-2');

      final downloads = google.requestsTo('googleusercontent.com');
      expect(downloads.map((r) => r.url.toString()), [
        'https://lh3.googleusercontent.com/pp/photo-a=w1280-h800',
        'https://lh3.googleusercontent.com/pp/photo-c=w1280-h800',
        'https://lh3.googleusercontent.com/pp/photo-bad=w1280-h800',
      ]);
      expect(
        downloads.every((r) => r.headers['Authorization'] == 'Bearer access-0'),
        isTrue,
      );

      expect(service.cachedPhotos.map((photo) => photo.id), [
        'photo-a',
        'photo-c',
      ]);
      final first = service.cachedPhotos.first;
      expect(first.filename, 'a.jpg');
      expect(first.source, CachedPhotoSource.googlePhotos);
      expect(p.dirname(first.localPath), service.photosDirectory.path);
      expect(await File(first.localPath).readAsBytes(), _jpeg);
      expect(service.cachedPhotos.last.localPath, endsWith('.png'));
      expect(service.totalCacheBytes, _jpeg.length + _png.length);

      final manifest = jsonDecode(
        await service.manifestFile.readAsString(),
      ) as Map<String, dynamic>;
      expect(manifest['photos'], hasLength(2));

      final delete = google.requests.where((r) => r.method == 'DELETE');
      expect(delete.single.url.path, '/v1/sessions/sess-1');
      final finished = service.activePickerSession!;
      expect(finished.isPolling, isFalse);
      expect(finished.isComplete, isTrue);
      expect(finished.importedCount, 2);
      expect(finished.statusMessage, 'Added 2 photos');
    });

    test('cached photos reload offline from the manifest', () async {
      await storeSignedIn();
      final online = build();
      await online.initialize();
      await online.startPickerSession();
      google.mediaItemsSet = true;
      await online.pollPickerSession();
      expect(online.cachedPhotos, hasLength(2));
      await File(online.cachedPhotos.last.localPath).delete();

      final offlineClient = MockClient(
        (_) async => throw const SocketException('offline'),
      );
      final offline = build(client: offlineClient);
      await offline.initialize();
      expect(offline.cachedPhotos.map((photo) => photo.id), ['photo-a']);
      expect(offline.currentPhoto!.filename, 'a.jpg');
    });

    test('refreshes an expired access token before calling the API', () async {
      await storeSignedIn(expiry: now.subtract(const Duration(minutes: 1)));
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      final refresh = google.requestsTo('oauth2.googleapis.com/token').single;
      expect(refresh.bodyFields['grant_type'], 'refresh_token');
      expect(refresh.bodyFields['refresh_token'], 'refresh-1');
      final create = google.requestsTo('/v1/sessions').single;
      expect(create.headers['Authorization'], 'Bearer access-1');
      final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
          .read();
      expect(stored!.refreshToken, 'refresh-1');
    });

    test('retries once with a refreshed token after a 401', () async {
      await storeSignedIn();
      google.rejectNextPickerCallWith401 = true;
      final service = build();
      await service.initialize();
      final session = await service.startPickerSession();
      expect(session, isNotNull);
      final creates = google.requestsTo('/v1/sessions');
      expect(creates.map((r) => r.headers['Authorization']), [
        'Bearer access-0',
        'Bearer access-1',
      ]);
    });

    test('requires sign-in before starting a session', () async {
      final service = build();
      await service.initialize();
      expect(await service.startPickerSession(), isNull);
      expect(service.lastError, contains('Sign in'));
      expect(google.requests, isEmpty);
    });

    test('expired sessions stop polling and are deleted', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      now = DateTime.utc(2026, 12, 20, 10, 0, 1);
      expect(await service.pollPickerSession(), isFalse);
      expect(service.activePickerSession!.isPolling, isFalse);
      expect(service.activePickerSession!.statusMessage, contains('expired'));
      expect(google.requests.where((r) => r.method == 'DELETE'), hasLength(1));
    });

    test(
      'refreshed timeoutIn keeps the session alive past the first one',
      () async {
        await storeSignedIn();
        google.expireTime = '2026-12-20T12:00:00Z';
        google.timeoutIn = '600s';
        final service = build();
        await service.initialize();
        await service.startPickerSession();

        for (var minute = 5; minute <= 25; minute += 5) {
          now = DateTime.utc(2026, 12, 20, 9, minute);
          expect(await service.pollPickerSession(), isFalse);
          expect(service.activePickerSession!.isPolling, isTrue);
        }
        expect(google.requests.where((r) => r.method == 'DELETE'), isEmpty);

        now = DateTime.utc(2026, 12, 20, 9, 35);
        expect(await service.pollPickerSession(), isFalse);
        expect(service.activePickerSession!.isPolling, isFalse);
        expect(service.activePickerSession!.statusMessage, contains('expired'));
        expect(
          google.requests.where((r) => r.method == 'DELETE'),
          hasLength(1),
        );
      },
    );

    test('poll responses update expireTime and pollInterval', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      expect(
        service.activePickerSession!.expiresAt,
        DateTime.utc(2026, 12, 20, 10),
      );

      google.expireTime = '2026-12-20T11:30:00Z';
      google.pollInterval = '7s';
      expect(await service.pollPickerSession(), isFalse);
      final refreshed = service.activePickerSession!;
      expect(refreshed.isPolling, isTrue);
      expect(refreshed.expiresAt, DateTime.utc(2026, 12, 20, 11, 30));
      expect(refreshed.pollInterval, const Duration(seconds: 7));

      for (final minute in [25, 50, 75]) {
        now = DateTime.utc(2026, 12, 20, 9).add(Duration(minutes: minute));
        expect(await service.pollPickerSession(), isFalse);
        expect(service.activePickerSession!.isPolling, isTrue);
      }
    });

    test('a changed poll interval reschedules auto polling', () async {
      await storeSignedIn();
      final service = GooglePhotosPickerService(
        preferences: prefs,
        cacheRoot: tempDir,
        client: google.client(),
        clock: () => now,
        autoAdvance: false,
      );
      addTearDown(service.dispose);
      await service.initialize();
      fakeAsync((async) {
        service.startPickerSession();
        async.flushMicrotasks();
        google.pollInterval = '10s';
        async.elapse(const Duration(seconds: 3));
        expect(google.requestsTo('/v1/sessions/sess-1'), hasLength(1));
        async.elapse(const Duration(seconds: 9));
        expect(google.requestsTo('/v1/sessions/sess-1'), hasLength(1));
        async.elapse(const Duration(seconds: 1));
        expect(google.requestsTo('/v1/sessions/sess-1'), hasLength(2));
        service.dispose();
      });
    });

    test('a zero timeoutIn from a poll ends the session as expired', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      google.timeoutIn = '0s';
      expect(await service.pollPickerSession(), isFalse);
      expect(service.activePickerSession!.isPolling, isFalse);
      expect(
        service.activePickerSession!.statusMessage,
        'The picker session expired. Start again.',
      );
      expect(google.requests.where((r) => r.method == 'DELETE'), hasLength(1));
    });

    test('an expireTime that passes ends the session as expired', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      google.expireTime = '2026-12-20T09:05:00Z';
      expect(await service.pollPickerSession(), isFalse);
      expect(service.activePickerSession!.isPolling, isTrue);
      now = DateTime.utc(2026, 12, 20, 9, 5);
      expect(await service.pollPickerSession(), isFalse);
      expect(service.activePickerSession!.isPolling, isFalse);
      expect(service.activePickerSession!.statusMessage, contains('expired'));
    });

    for (final status in [404, 410]) {
      test('a $status poll reply ends the session as expired', () async {
        await storeSignedIn();
        final service = build();
        await service.initialize();
        await service.startPickerSession();
        google.sessionGetStatus = status;
        expect(await service.pollPickerSession(), isFalse);
        final session = service.activePickerSession!;
        expect(session.isPolling, isFalse);
        expect(
          session.statusMessage,
          'The picker session expired. Start again.',
        );
        expect(service.lastError, isNull);
        expect(await service.pollPickerSession(), isFalse);
        expect(
          google
              .requestsTo('/v1/sessions/sess-1')
              .where((r) => r.method == 'GET'),
          hasLength(1),
        );
      });
    }

    test(
      'a failed media listing ends the session instead of hanging',
      () async {
        await storeSignedIn();
        google.failMediaItems = true;
        final service = build();
        await service.initialize();
        await service.startPickerSession();
        google.mediaItemsSet = true;
        expect(await service.pollPickerSession(), isFalse);
        final session = service.activePickerSession!;
        expect(session.isPolling, isFalse);
        expect(session.isComplete, isTrue);
        expect(session.statusMessage, contains('Could not download'));
        expect(service.lastError, isNotNull);
        expect(
          google.requests.where((r) => r.method == 'DELETE'),
          hasLength(1),
        );
      },
    );

    test('a session cancelled mid-download is not resurrected', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      google.mediaItemsSet = true;
      google.holdMediaItems = Completer<void>();
      final poll = service.pollPickerSession();
      while (google.requestsTo('/v1/mediaItems').isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      await service.cancelPickerSession();
      google.holdMediaItems!.complete();
      await poll;
      expect(service.activePickerSession, isNull);
    });

    test('photos on non-Google hosts are never sent the token', () async {
      await storeSignedIn();
      google.baseUrlPrefix = 'https://evil.example/pp/';
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      google.mediaItemsSet = true;
      expect(await service.pollPickerSession(), isTrue);
      expect(google.requestsTo('evil.example'), isEmpty);
      expect(service.cachedPhotos, isEmpty);
    });

    test('cancelPickerSession deletes the remote session', () async {
      await storeSignedIn();
      final service = build();
      await service.initialize();
      await service.startPickerSession();
      await service.cancelPickerSession();
      expect(service.activePickerSession, isNull);
      expect(google.requests.where((r) => r.method == 'DELETE'), hasLength(1));
    });

    test('auto polling follows the session poll interval', () async {
      await storeSignedIn();
      final service = GooglePhotosPickerService(
        preferences: prefs,
        cacheRoot: tempDir,
        client: google.client(),
        clock: () => now,
        autoAdvance: false,
      );
      addTearDown(service.dispose);
      await service.initialize();
      fakeAsync((async) {
        service.startPickerSession();
        async.flushMicrotasks();
        expect(google.requestsTo('/v1/sessions/sess-1'), isEmpty);
        async.elapse(const Duration(seconds: 3));
        expect(google.requestsTo('/v1/sessions/sess-1'), hasLength(1));
        async.elapse(const Duration(seconds: 3));
        expect(google.requestsTo('/v1/sessions/sess-1'), hasLength(2));
        service.dispose();
        async.elapse(const Duration(seconds: 30));
        expect(google.requestsTo('/v1/sessions/sess-1'), hasLength(2));
      });
    });

    test('a slow_down reply after dispose does not re-arm polling', () async {
      final service = GooglePhotosPickerService(
        preferences: prefs,
        cacheRoot: tempDir,
        client: google.client(),
        clock: () => now,
        autoAdvance: false,
      );
      await service.initialize();
      await service.configureOAuth(clientId: 'client-1');
      fakeAsync((async) {
        service.startDeviceSignIn();
        async.flushMicrotasks();
        google.devicePollResponses.add('slow_down');
        service.pollDeviceSignIn();
        service.dispose();
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  group('1-scan relay connect', () {
    const relay = 'https://relay.test';

    Map<String, dynamic> lastJsonBody(String path) =>
        jsonDecode(google.requestsTo('relay.test$path').last.body)
            as Map<String, dynamic>;

    test('normalizes the relay URL and configures without a client', () async {
      final service = build(defaultRelayBaseUrl: '  $relay//  ');
      await service.initialize();
      expect(service.relayBaseUrl, relay);
      expect(service.hasRelayConfig, isTrue);
      expect(service.usesRelay, isTrue);
      expect(service.isConfigured, isTrue);
      expect(service.isSignedIn, isFalse);
      expect(service.hasBuildDefaultOAuthConfig, isFalse);

      expect(normalizeRelayBaseUrl('http://relay.test'), '');
      expect(
        normalizeRelayBaseUrl('http://127.0.0.1:8787/'),
        'http://127.0.0.1:8787',
      );
      expect(
        normalizeRelayBaseUrl('http://localhost:8787'),
        'http://localhost:8787',
      );
      expect(normalizeRelayBaseUrl('ftp://relay.test'), '');
      expect(normalizeRelayBaseUrl(''), '');
      expect(normalizeRelayBaseUrl(null), '');
    });

    test('a custom OAuth client turns the relay off', () async {
      final service = build(defaultRelayBaseUrl: relay);
      await service.initialize();
      await service.configureOAuth(clientId: 'mine.apps.googleusercontent.com');
      expect(service.hasCustomOAuthOverride, isTrue);
      expect(service.usesRelay, isFalse);
      expect(await service.startRelayConnect(), isNull);
      expect(google.requestsTo('relay.test'), isEmpty);
      await service.resetOAuthConfiguration();
      expect(service.usesRelay, isTrue);
    });

    test(
      'happy path: one scan signs in, picks, downloads and caches',
      () async {
        final service = build(defaultRelayBaseUrl: relay);
        await service.initialize();

        final challenge = await service.startRelayConnect();
        expect(challenge, isNotNull);
        expect(
          challenge!.qrUrl.toString(),
          'https://relay.test/start?s=${'a' * 64}',
        );
        expect(challenge.pollInterval, const Duration(seconds: 2));
        expect(challenge.expiresAt, now.add(const Duration(seconds: 600)));
        expect(service.pendingRelayConnect, same(challenge));

        expect(await service.pollRelayConnect(), RelayConnectStatus.pending);
        expect(lastJsonBody('/claim'), {
          'sessionId': 'a' * 64,
          'claimSecret': 'b' * 64,
        });
        expect(service.isSignedIn, isFalse);

        google.relayClaimResponses.add(google.relayReady);
        expect(await service.pollRelayConnect(), RelayConnectStatus.ready);
        expect(service.pendingRelayConnect, isNull);
        expect(service.isSignedIn, isTrue);
        expect(service.isSignedInViaRelay, isTrue);
        expect(service.hasCustomOAuthOverride, isFalse);
        expect(service.activePickerSession?.id, 'sess-1');
        expect(service.activePickerSession?.isPolling, isTrue);

        final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
            .read();
        expect(stored!.viaRelay, isTrue);
        expect(stored.clientId, relayClientIdSentinel);
        expect(stored.accessToken, 'relay-access');
        expect(stored.refreshToken, 'relay-refresh');

        expect(await service.pollPickerSession(), isFalse);
        google.mediaItemsSet = true;
        expect(await service.pollPickerSession(), isTrue);
        expect(service.activePickerSession!.importedCount, 2);
        expect(service.cachedPhotos.map((photo) => photo.id), [
          'photo-a',
          'photo-c',
        ]);
        final downloads = google.requestsTo('lh3.googleusercontent.com');
        expect(
          downloads.every(
            (r) => r.headers['Authorization'] == 'Bearer relay-access',
          ),
          isTrue,
        );
        expect(google.requestsTo('oauth2.googleapis.com/token'), isEmpty);
      },
    );

    test('relay tokens refresh through the relay', () async {
      await SharedPreferencesGooglePhotosTokenStore(prefs).write(
        GooglePhotosCredentials(
          clientId: relayClientIdSentinel,
          viaRelay: true,
          accessToken: 'stale',
          refreshToken: 'relay-refresh',
          tokenExpiry: now.subtract(const Duration(minutes: 1)),
        ),
      );
      final service = build(defaultRelayBaseUrl: relay);
      await service.initialize();
      expect(service.isSignedInViaRelay, isTrue);

      expect(await service.startPickerSession(), isNotNull);
      expect(lastJsonBody('/refresh'), {'refreshToken': 'relay-refresh'});
      expect(
        google.requestsTo('photospicker').first.headers['Authorization'],
        'Bearer relay-refreshed-1',
      );
      expect(google.requestsTo('oauth2.googleapis.com/token'), isEmpty);
      final stored = await SharedPreferencesGooglePhotosTokenStore(prefs)
          .read();
      expect(stored!.accessToken, 'relay-refreshed-1');
      expect(stored.refreshToken, 'relay-refresh');
      expect(stored.viaRelay, isTrue);
    });

    test(
      'invalid_grant from the relay drops tokens and asks to reconnect',
      () async {
        await SharedPreferencesGooglePhotosTokenStore(prefs).write(
          GooglePhotosCredentials(
            clientId: relayClientIdSentinel,
            viaRelay: true,
            accessToken: 'stale',
            refreshToken: 'revoked',
            tokenExpiry: now.subtract(const Duration(minutes: 1)),
          ),
        );
        google.relayRefreshInvalidGrant = true;
        final service = build(defaultRelayBaseUrl: relay);
        await service.initialize();

        expect(await service.startPickerSession(), isNull);
        expect(service.isSignedIn, isFalse);
        expect(service.usesRelay, isTrue);
        expect(service.lastError, contains('Connect again'));
        expect(
          await SharedPreferencesGooglePhotosTokenStore(prefs).read(),
          isNull,
        );
      },
    );

    test('cancelling mid-claim does not sign in with late tokens', () async {
      final service = build(defaultRelayBaseUrl: relay);
      await service.initialize();
      await service.startRelayConnect();
      google.holdRelayClaim = Completer<void>();
      google.relayClaimResponses.add(google.relayReady);

      final poll = service.pollRelayConnect();
      await Future<void>.delayed(Duration.zero);
      service.cancelRelayConnect();
      google.holdRelayClaim!.complete();

      expect(await poll, RelayConnectStatus.idle);
      expect(service.isSignedIn, isFalse);
      expect(service.activePickerSession, isNull);
      expect(
        await SharedPreferencesGooglePhotosTokenStore(prefs).read(),
        isNull,
      );
    });

    test('signing out mid-claim does not sign in with late tokens', () async {
      final service = build(defaultRelayBaseUrl: relay);
      await service.initialize();
      await service.startRelayConnect();
      google.holdRelayClaim = Completer<void>();
      google.relayClaimResponses.add(google.relayReady);

      final poll = service.pollRelayConnect();
      await Future<void>.delayed(Duration.zero);
      final signOut = service.signOut();
      google.holdRelayClaim!.complete();
      await signOut;

      expect(await poll, RelayConnectStatus.idle);
      expect(service.isSignedIn, isFalse);
    });

    test('a relay error ends the connect with a safe message', () async {
      final service = build(defaultRelayBaseUrl: relay);
      await service.initialize();
      await service.startRelayConnect();
      google.relayClaimResponses.add(
        () => http.Response(
          jsonEncode({'status': 'error', 'error': 'Sign-in was cancelled'}),
          200,
        ),
      );
      expect(await service.pollRelayConnect(), RelayConnectStatus.failed);
      expect(service.pendingRelayConnect, isNull);
      expect(service.lastError, contains('Sign-in was cancelled'));
      expect(service.isSignedIn, isFalse);
    });

    test('an expired relay session stops polling', () async {
      final service = build(defaultRelayBaseUrl: relay);
      await service.initialize();
      await service.startRelayConnect();
      now = now.add(const Duration(minutes: 11));
      expect(await service.pollRelayConnect(), RelayConnectStatus.expired);
      expect(service.pendingRelayConnect, isNull);
      expect(service.lastError, contains('expired'));
    });

    test('signing out of a relay session forgets the relay tokens', () async {
      final service = build(defaultRelayBaseUrl: relay);
      await service.initialize();
      await service.startRelayConnect();
      google.relayClaimResponses.add(google.relayReady);
      await service.pollRelayConnect();
      await service.signOut();
      expect(service.isSignedIn, isFalse);
      expect(service.usesRelay, isTrue);
      expect(
        await SharedPreferencesGooglePhotosTokenStore(prefs).read(),
        isNull,
      );
      expect(
        google
            .requestsTo('oauth2.googleapis.com/revoke')
            .single
            .bodyFields['token'],
        'relay-refresh',
      );
    });

    test('credentials JSON keeps viaRelay and defaults it to false', () {
      const relayCreds = GooglePhotosCredentials(
        clientId: relayClientIdSentinel,
        viaRelay: true,
      );
      expect(relayCreds.toJson()['viaRelay'], isTrue);
      expect(
        GooglePhotosCredentials.fromJson(relayCreds.toJson()).viaRelay,
        isTrue,
      );
      expect(
        GooglePhotosCredentials.fromJson({'clientId': 'legacy'}).viaRelay,
        isFalse,
      );
      expect(
        const GooglePhotosCredentials(clientId: 'x').toJson(),
        isNot(contains('viaRelay')),
      );
    });
  });

  group('local cache and slideshow', () {
    test(
      'importLocalFiles copies photos, skips non-images and dupes',
      () async {
        final service = build();
        await service.initialize();
        final files = await writeLocalFiles(2);
        final notPhoto = await File(p.join(tempDir.path, 'source', 'notes.txt'))
            .writeAsString('hello');
        expect(await service.importLocalFiles([...files, notPhoto]), 2);
        expect(service.lastError, contains('notes.txt'));
        expect(service.cachedPhotos.map((photo) => photo.filename), [
          'local_0.jpg',
          'local_1.jpg',
        ]);
        expect(
          service.cachedPhotos.every(
            (photo) => photo.source == CachedPhotoSource.local,
          ),
          isTrue,
        );
        expect(
          service.cachedPhotos.first.localPath,
          startsWith(service.photosDirectory.path),
        );
        expect(await service.importLocalFiles(files), 0);
        expect(service.cachedPhotos, hasLength(2));
      },
    );

    test('next and previous wrap in sequential order', () async {
      final service = build();
      await service.initialize();
      service.setShuffleEnabled(false);
      await service.importLocalFiles(await writeLocalFiles(3));
      expect(service.currentIndex, 0);
      service.nextPhoto();
      service.nextPhoto();
      expect(service.currentIndex, 2);
      service.nextPhoto();
      expect(service.currentIndex, 0);
      service.previousPhoto();
      expect(service.currentIndex, 2);
      service.previousPhoto();
      service.previousPhoto();
      service.previousPhoto();
      expect(service.currentIndex, 2);
    });

    test('shuffle is on by default', () async {
      final service = build();
      await service.initialize();
      expect(service.shuffleEnabled, isTrue);
    });

    test(
      'smart shuffle deals every photo once per deck, never back to back',
      () async {
        for (var seed = 0; seed < 40; seed++) {
          final service = build(random: Random(seed));
          await service.initialize();
          if (seed == 0) {
            await service.importLocalFiles(await writeLocalFiles(5));
          }
          expect(service.cachedPhotos, hasLength(5));
          var previous = service.currentIndex;
          for (var deck = 0; deck < 6; deck++) {
            final dealt = <int>[];
            for (var i = 0; i < 5; i++) {
              final upcoming = service.upcomingPhoto;
              service.nextPhoto();
              expect(service.currentPhoto!.id, upcoming!.id);
              expect(service.currentIndex, isNot(previous));
              previous = service.currentIndex;
              dealt.add(service.currentIndex);
            }
            expect(dealt.toSet(), {0, 1, 2, 3, 4}, reason: 'seed $seed');
          }
          service.dispose();
        }
      },
    );

    test('back and forward still works with smart shuffle', () async {
      final service = build(random: Random(7));
      await service.initialize();
      await service.importLocalFiles(await writeLocalFiles(5));
      service.nextPhoto();
      final last = service.currentIndex;
      service.nextPhoto();
      expect(service.currentIndex, isNot(last));
      service.previousPhoto();
      expect(service.currentIndex, last);
    });

    test('in-order mode plays sequentially and previews the next', () async {
      final service = build(random: Random(3));
      await service.initialize();
      await service.importLocalFiles(await writeLocalFiles(4));
      service.setShuffleEnabled(false);
      expect(service.shuffleEnabled, isFalse);
      final order = <int>[];
      for (var i = 0; i < 6; i++) {
        final upcoming = service.upcomingPhoto;
        service.nextPhoto();
        expect(service.currentPhoto!.id, upcoming!.id);
        order.add(service.currentIndex);
      }
      expect(order, [1, 2, 3, 0, 1, 2]);
    });

    test('upcomingPhoto never advances the slideshow', () async {
      final service = build(random: Random(11));
      await service.initialize();
      await service.importLocalFiles(await writeLocalFiles(4));
      final first = service.upcomingPhoto;
      expect(service.upcomingPhoto!.id, first!.id);
      expect(service.currentIndex, 0);
    });

    test('removePhoto deletes the file and keeps the index valid', () async {
      final service = build();
      await service.initialize();
      service.setShuffleEnabled(false);
      await service.importLocalFiles(await writeLocalFiles(3));
      service.nextPhoto();
      service.nextPhoto();
      final last = service.currentPhoto!;
      expect(await service.removePhoto(last.id), isTrue);
      expect(await File(last.localPath).exists(), isFalse);
      expect(service.currentIndex, 1);
      expect(service.cachedPhotos, hasLength(2));
      final first = service.cachedPhotos.first;
      expect(await service.removePhoto(first.id), isTrue);
      expect(service.currentIndex, 0);
      expect(await service.removePhoto('missing'), isFalse);

      final reloaded = build();
      await reloaded.initialize();
      expect(reloaded.cachedPhotos, hasLength(1));
    });

    test('clearCache removes every cached photo', () async {
      final service = build();
      await service.initialize();
      await service.importLocalFiles(await writeLocalFiles(2));
      await service.clearCache();
      expect(service.cachedPhotos, isEmpty);
      expect(service.currentPhoto, isNull);
      expect(service.totalCacheBytes, 0);
      expect(await service.photosDirectory.exists(), isFalse);
      final reloaded = build();
      await reloaded.initialize();
      expect(reloaded.cachedPhotos, isEmpty);
    });

    test('slide interval is clamped and persisted', () async {
      final service = build();
      await service.initialize();
      expect(service.slideIntervalSeconds, defaultSlideIntervalSeconds);
      await service.setSlideIntervalSeconds(1);
      expect(service.slideIntervalSeconds, minSlideIntervalSeconds);
      await service.setSlideIntervalSeconds(90);
      expect(prefs.getInt(photosIntervalPrefKey), 90);
      final reloaded = build();
      await reloaded.initialize();
      expect(reloaded.slideIntervalSeconds, 90);
    });

    test('auto advance follows the interval and stops when paused', () async {
      final service = build(autoAdvance: true);
      await service.initialize();
      service.setShuffleEnabled(false);
      await service.importLocalFiles(await writeLocalFiles(3));
      fakeAsync((async) {
        service.togglePause();
        service.togglePause();
        expect(service.isPaused, isFalse);
        async.elapse(const Duration(seconds: 59));
        expect(service.currentIndex, 0);
        async.elapse(const Duration(seconds: 1));
        expect(service.currentIndex, 1);
        async.elapse(const Duration(seconds: 60));
        expect(service.currentIndex, 2);
        service.togglePause();
        expect(service.isPaused, isTrue);
        async.elapse(const Duration(minutes: 10));
        expect(service.currentIndex, 2);
        service.dispose();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('a corrupt manifest entry is skipped, valid photos survive', () async {
      final seeded = build();
      await seeded.initialize();
      await seeded.importLocalFiles(await writeLocalFiles(2));
      final manifest = jsonDecode(
        await seeded.manifestFile.readAsString(),
      ) as Map<String, dynamic>;
      (manifest['photos'] as List).insertAll(1, [
        'not an entry',
        {'id': 42, 'bytes': 'many'},
      ]);
      await seeded.manifestFile.writeAsString(jsonEncode(manifest));

      final reloaded = build();
      await reloaded.initialize();
      expect(reloaded.cachedPhotos.map((photo) => photo.filename), [
        'local_0.jpg',
        'local_1.jpg',
      ]);
    });

    test('the cache evicts the oldest photos past the count cap', () async {
      final service = build(maxCachedPhotos: 3);
      await service.initialize();
      final files = await writeLocalFiles(5);
      for (final file in files) {
        now = now.add(const Duration(minutes: 1));
        await service.importLocalFiles([file]);
      }
      expect(service.cachedPhotos.map((photo) => photo.filename), [
        'local_2.jpg',
        'local_3.jpg',
        'local_4.jpg',
      ]);
      final remaining = await service.photosDirectory.list().toList();
      expect(remaining, hasLength(3));
      final reloaded = build(maxCachedPhotos: 3);
      await reloaded.initialize();
      expect(reloaded.cachedPhotos, hasLength(3));
    });

    test('the cache evicts the oldest photos past the byte cap', () async {
      final perPhoto = _jpeg.length + 1;
      final service = build(maxCacheBytes: perPhoto * 2);
      await service.initialize();
      final files = await writeLocalFiles(3);
      for (final file in files) {
        now = now.add(const Duration(minutes: 1));
        await service.importLocalFiles([file]);
      }
      expect(service.cachedPhotos.map((photo) => photo.filename), [
        'local_1.jpg',
        'local_2.jpg',
      ]);
      expect(service.totalCacheBytes, perPhoto * 2);
    });
  });

  group('helpers', () {
    test('parseGoogleDuration reads protobuf duration strings', () {
      expect(parseGoogleDuration('5s'), const Duration(seconds: 5));
      expect(parseGoogleDuration('1.5s'), const Duration(milliseconds: 1500));
      expect(parseGoogleDuration('soon'), isNull);
      expect(parseGoogleDuration(null), isNull);
    });

    test('imageExtensionFor sniffs common photo formats', () {
      expect(imageExtensionFor(_jpeg), 'jpg');
      expect(imageExtensionFor(_png), 'png');
      expect(imageExtensionFor(ascii.encode('GIF89a')), 'gif');
      expect(
        imageExtensionFor(ascii.encode('RIFF\x00\x00\x00\x00WEBPVP8')),
        'webp',
      );
      expect(
        imageExtensionFor(ascii.encode('\x00\x00\x00\x18ftypheic')),
        'heic',
      );
      expect(
        imageExtensionFor(ascii.encode('\x00\x00\x00\x18ftypmif1')),
        'heic',
      );
      expect(imageExtensionFor(utf8.encode('<html>')), isNull);
    });

    test('imageExtensionFor rejects MP4 and other ftyp video brands', () {
      for (final brand in ['isom', 'mp42', 'qt  ', 'M4V ', 'avc1']) {
        expect(
          imageExtensionFor(ascii.encode('\x00\x00\x00\x18ftyp$brand')),
          isNull,
          reason: brand,
        );
      }
      expect(imageExtensionFor(ascii.encode('\x00\x00\x00\x18ftyp')), isNull);
    });

    test('isTrustedGoogleUri only allows HTTPS Google content hosts', () {
      expect(
        isTrustedGoogleUri(Uri.parse('https://lh3.googleusercontent.com/x')),
        isTrue,
      );
      expect(
        isTrustedGoogleUri(Uri.parse('https://photospicker.googleapis.com/v1')),
        isTrue,
      );
      expect(
        isTrustedGoogleUri(Uri.parse('http://lh3.googleusercontent.com/x')),
        isFalse,
      );
      expect(
        isTrustedGoogleUri(
          Uri.parse('https://lh3.googleusercontent.com.evil.example/x'),
        ),
        isFalse,
      );
      expect(isTrustedGoogleUri(Uri.parse('https://evil.example/x')), isFalse);
    });
  });
}

class _ThrowingTokenStore implements GooglePhotosTokenStore {
  @override
  Future<GooglePhotosCredentials?> read() async =>
      throw StateError('keystore unavailable');

  @override
  Future<void> write(GooglePhotosCredentials credentials) async {}

  @override
  Future<void> clear() async {}
}

class _FailingWriteTokenStore implements GooglePhotosTokenStore {
  final GooglePhotosCredentials? initial;
  int writeAttempts = 0;
  int clearAttempts = 0;

  _FailingWriteTokenStore(this.initial);

  @override
  Future<GooglePhotosCredentials?> read() async => initial;

  @override
  Future<void> write(GooglePhotosCredentials credentials) async {
    writeAttempts++;
    throw StateError('keystore write failed');
  }

  @override
  Future<void> clear() async {
    clearAttempts++;
    throw StateError('keystore clear failed');
  }
}
