import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/account/credential_store.dart'
    show kDecentOAuthQuarantineRecord, kDecentOAuthQuarantineStoreKey;
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';

const String _base = 'https://decentespresso.com';
const String _tokenUrl = '$_base/support/oauth2/token';
const String _logoutUrl = '$_base/support/api/logout';
const String _api = '$_base/support/api';
const String _legacyEmail = 'owner@example.com';
const String _legacyPassword = 'legacy-token';

final Uri _redirect = Uri.parse('com.decentespresso.decaid:/oauth2redirect');
final Uri _accountUri = Uri.parse('$_api/account');
final Uri _snUri = Uri.parse('$_api/sn');

class _MemoryStore implements CredentialStore {
  _MemoryStore([Map<String, String>? values])
    : values = <String, String>{...?values};

  final Map<String, String> values;
  final List<String> reads = <String>[];
  final List<String> operations = <String>[];
  String? failingReadKey;
  String? failingWriteKey;
  String? failingDeleteKey;
  bool corruptSessionReadBack = false;
  int sessionReadBackFaults = 0;
  bool sessionReadBackThrows = false;
  bool _sessionReadBackFault = false;
  bool corruptRetirementReadBack = false;
  int retirementReadFaults = 0;
  bool failRetirementPromotion = false;
  bool failRetirementWriteAck = false;
  String? gatedWriteKey;
  Completer<void>? writeGate;
  Completer<void>? writeStarted;
  final Set<String> failingDeleteKeys = <String>{};
  final Map<String, List<Object>> stateWriteFailureQueue =
      <String, List<Object>>{};

  /// Successive writes of one envelope state consume these steps first:
  /// `after` applies the write and then fails its read-back, `before` throws
  /// without applying.
  final Map<String, List<String>> stateWriteSteps = <String, List<String>>{};
  bool stagedDeleteAppliedThenFailed = false;
  String? gatedReadKey;
  Completer<void>? readGate;
  Completer<void>? readStarted;

  @override
  Future<String?> read({required String key}) async {
    reads.add(key);
    if (key == failingReadKey) throw StateError('read failed: $key');
    if (key == kDecentLegacyRetiredStoreKey && retirementReadFaults > 0) {
      retirementReadFaults--;
      throw StateError('read failed: $key');
    }
    if (key == gatedReadKey) {
      gatedReadKey = null;
      readStarted?.complete();
      await readGate!.future;
    }
    final value = values[key];
    if (key == kDecentLegacyRetiredStoreKey && corruptRetirementReadBack) {
      return '${value ?? ''}#';
    }
    if (key == kDecentOAuthSessionStoreKey) {
      if (_sessionReadBackFault) {
        _sessionReadBackFault = false;
        if (sessionReadBackThrows) {
          throw StateError('session read-back failed');
        }
        return '${value ?? ''}#';
      }
      if (corruptSessionReadBack) return '${value ?? ''}#';
    }
    return value;
  }

  @override
  Future<void> write({required String key, required String value}) async {
    if (key == failingWriteKey) throw StateError('write failed: $key');
    if (key == kDecentLegacyRetiredStoreKey &&
        failRetirementPromotion &&
        values[key] != null) {
      throw StateError('write failed: $key');
    }
    final state = key == kDecentOAuthSessionStoreKey ? _stateOf(value) : null;
    var failsReadBack = false;
    final steps = state == null ? null : stateWriteSteps[state];
    if (steps != null && steps.isNotEmpty) {
      final step = steps.removeAt(0);
      if (step == 'before') throw StateError('the $state write was refused');
      failsReadBack = step == 'after';
    }
    final queued =
        stateWriteFailureQueue[key == kDecentOAuthSessionStoreKey
            ? _stateOf(value)
            : null];
    if (queued != null && queued.isNotEmpty) throw queued.removeAt(0);
    final gate = writeGate;
    if (gate != null && (gatedWriteKey == null || gatedWriteKey == key)) {
      if (!(writeStarted?.isCompleted ?? true)) writeStarted!.complete();
      await gate.future;
    }
    values[key] = value;
    operations.add('write:$key');
    if (failsReadBack) _sessionReadBackFault = true;
    if (key == kDecentLegacyRetiredStoreKey && failRetirementWriteAck) {
      throw StateError('write acknowledgement failed: $key');
    }
    if (key == kDecentOAuthSessionStoreKey && sessionReadBackFaults > 0) {
      sessionReadBackFaults--;
      _sessionReadBackFault = true;
    }
  }

  @override
  Future<void> delete({required String key}) async {
    if (key == failingDeleteKey) throw StateError('delete failed: $key');
    if (failingDeleteKeys.contains(key)) {
      throw StateError('delete failed: $key');
    }
    values.remove(key);
    operations.add('delete:$key');
    if (key == kDecentOAuthSessionStagedStoreKey &&
        stagedDeleteAppliedThenFailed) {
      throw StateError('the staged delete was not acknowledged');
    }
  }

  static String? _stateOf(String envelope) {
    try {
      final decoded = jsonDecode(envelope);
      if (decoded is! Map<String, Object?>) return null;
      final state = decoded['state'];
      return state is String ? state : null;
    } on FormatException {
      return null;
    }
  }
}

class _Browser implements OAuthBrowserAdapter, OAuthWebsiteSignOutLauncher {
  _Browser({this.authorize = true});

  bool authorize;
  int launches = 0;
  Uri? lastAuthorizationUri;
  bool signOutResult = true;
  Object? signOutFailure;
  final List<Uri> signOutUris = <Uri>[];

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async {
    launches++;
    lastAuthorizationUri = authorizationUri;
    if (!authorize) return null;
    final state =
        validator.expectedState ?? authorizationUri.queryParameters['state'];
    if (state == null) return null;
    return _redirect.replace(
      queryParameters: <String, String>{'code': 'code-1', 'state': state},
    );
  }

  @override
  Future<void> close() async {}

  @override
  Future<bool> openSignOutPage(Uri uri) async {
    signOutUris.add(uri);
    final failure = signOutFailure;
    if (failure != null) throw failure;
    return signOutResult;
  }
}

/// Emulates a real transport: a request whose abort trigger already completed
/// is not dispatched.
class _AbortAwareClient extends http.BaseClient {
  _AbortAwareClient(this._inner);

  final http.Client _inner;
  final List<Uri> abortable = <Uri>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final trigger = request is http.AbortableRequest
        ? request.abortTrigger
        : null;
    if (trigger == null) return _inner.send(request);
    abortable.add(request.url);
    var aborted = false;
    unawaited(trigger.then((_) => aborted = true));
    await Future<void>.value();
    if (aborted) {
      throw http.ClientException('request aborted', request.url);
    }
    return _inner.send(request);
  }
}

class _World {
  _World({
    Map<String, String>? stored,
    bool authorize = true,
    http.BaseClient Function(http.Client)? clientWrapper,
  }) : store = _MemoryStore(stored),
       browser = _Browser(authorize: authorize) {
    final inner = MockClient(_handle);
    httpClient = clientWrapper?.call(inner) ?? inner;
    client = DecentOAuthClient(
      httpClient: httpClient,
      browserAdapter: browser,
      redirectUri: _redirect,
    );
    provider = DecentOAuthSessionProvider(
      client: client,
      credentialStore: store,
      quarantine: store,
    );
  }

  final _MemoryStore store;
  final _Browser browser;
  late final http.Client httpClient;
  late final DecentOAuthClient client;
  late final DecentOAuthSessionProvider provider;

  final List<http.Request> requests = <http.Request>[];
  int tokenCalls = 0;
  String bearerAccountId = 'acct-1';
  String? bearerIdentityRaw;
  bool bearerIdentityHeld = false;
  Completer<void>? bearerIdentityHold;
  Completer<void>? bearerIdentityStarted;
  int bearerIdentityStatus = 200;
  String? legacyAccountId = 'acct-1';
  String identityEmail = _legacyEmail;
  int legacyIdentityStatus = 200;
  int tokenStatus = 200;
  String snBody = '1337 DE-DE1220V-00001';
  String snErrorBody = '';
  int snStatus = 200;
  int supportStatus = 200;
  int appLogStatus = 200;
  Completer<void>? snGate;
  Completer<void>? tokenHold;
  Completer<void>? appLogHold;
  Completer<void>? legacyIdentityHold;
  Completer<void>? legacyIdentityStarted;
  Completer<void>? logoutHold;
  Completer<void>? logoutStarted;

  _World fork() => _World(stored: Map<String, String>.of(store.values));

  DecentAccountService service() => DecentAccountService(
    httpClient: httpClient,
    credentialStore: store,
    baseUrl: _base,
    oauthClient: client,
    oauthSessionProvider: provider,
  );

  List<http.Request> apiRequests() => requests
      .where(
        (request) =>
            request.url.toString().startsWith(_api) &&
            request.url.toString() != _logoutUrl,
      )
      .toList();

  Future<http.Response> _handle(http.Request request) async {
    requests.add(request);
    final url = request.url.toString();
    if (url == _tokenUrl) {
      tokenCalls++;
      final hold = tokenHold;
      if (hold != null) await hold.future;
      if (tokenStatus != 200) {
        return http.Response('{"error":"invalid_grant"}', tokenStatus);
      }
      return http.Response(
        jsonEncode(<String, Object?>{
          'access_token': 'at-$tokenCalls',
          'refresh_token': 'rt-$tokenCalls',
          'expires_in': 3600,
        }),
        200,
      );
    }
    if (url == _logoutUrl) {
      final hold = logoutHold;
      if (hold != null) {
        logoutStarted?.complete();
        await hold.future;
      }
      return http.Response('', 204);
    }
    if (request.url == _accountUri) {
      final authorization = request.headers['authorization'] ?? '';
      if (authorization.startsWith('Bearer ')) {
        if (bearerIdentityStatus != 200) {
          return http.Response('', bearerIdentityStatus);
        }
        final body =
            bearerIdentityRaw ??
            jsonEncode(<String, Object?>{
              'account_id': bearerAccountId,
              'email': identityEmail,
            });
        final hold = bearerIdentityHold;
        if (hold != null && !bearerIdentityHeld) {
          bearerIdentityHeld = true;
          bearerIdentityStarted?.complete();
          await hold.future;
        }
        return http.Response(body, 200);
      }
      if (legacyIdentityStatus != 200) {
        return http.Response('', legacyIdentityStatus);
      }
      final hold = legacyIdentityHold;
      if (hold != null) {
        legacyIdentityStarted?.complete();
        await hold.future;
      }
      final accountId = legacyAccountId;
      return http.Response(
        jsonEncode(<String, Object?>{'account_id': ?accountId}),
        200,
      );
    }
    if (request.url.path == '/support/api/sn') {
      final gate = snGate;
      if (gate != null) await gate.future;
      if (snStatus != 200) return http.Response(snErrorBody, snStatus);
      return http.Response(snBody, 200);
    }
    if (request.url.path == '/support/api/email') {
      if (supportStatus != 200) return http.Response('', supportStatus);
      return http.Response('{"messageId":"55"}', 200);
    }
    if (request.url.path == '/support/api/applog_upload') {
      final hold = appLogHold;
      if (hold != null) await hold.future;
      if (appLogStatus != 200) return http.Response('', appLogStatus);
      return http.Response('', 200);
    }
    if (request.url.path == '/support/api/login_test') {
      return http.Response('cryptpw_legacy', 200);
    }
    return http.Response('ok', 200);
  }
}

void _seedLegacy(_World world) {
  world.store.values['email'] = _legacyEmail;
  world.store.values['password'] = _legacyPassword;
}

String _uninstalledRecord() =>
    jsonEncode(<String, Object?>{'v': 1, 'state': 'neverInstalled'});

String _activeSession(String accountId) => jsonEncode(<String, Object?>{
  'v': 1,
  'state': 'active',
  'accountId': accountId,
  'accessToken': 'at-1',
  'refreshToken': 'rt-1',
  'expiresAt': clock
      .now()
      .add(const Duration(hours: 1))
      .toUtc()
      .toIso8601String(),
});

final Matcher _noInstalledSession = predicate<String?>(
  (stored) =>
      stored == null ||
      (stored.contains('neverInstalled') && !stored.contains('Token')),
  'no installed account session',
);

void _seedLegacyMachines(_World world, List<Map<String, dynamic>> machines) {
  world.store.values['registered_machines'] = jsonEncode(<String, Object?>{
    'account': _legacyEmail,
    'machines': machines,
  });
}

void _seedLegacyMappings(_World world, List<Map<String, String>> mappings) {
  world.store.values['identity_mappings'] = jsonEncode(<String, Object?>{
    'account': _legacyEmail,
    'mappings': mappings,
  });
}

Map<String, String> _singleMachine() => <String, String>{
  'serial': '1337',
  'sku': 'DE-DE1220V-00001',
  'model': 'DE1',
};

Matcher _throwsOAuthSession(DecentOAuthSessionErrorKind kind) => throwsA(
  isA<DecentOAuthSessionException>().having((e) => e.kind, 'kind', kind),
);

DecentAccountService _gateOffFor(_World world) => DecentAccountService(
  httpClient: world.httpClient,
  credentialStore: world.store,
  baseUrl: _base,
);

void main() {
  group('sign-in and migration', () {
    test('sign-in installs a verified session and uses Bearer', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      expect(service.oauthEnabled, isTrue);

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.signedIn);
      expect(world.store.values[kDecentOAuthSessionStoreKey], contains('at-1'));
      expect(await service.hasLinkedAccount(), isTrue);
      expect(await service.isLoggedIn(), isTrue);
      expect(await service.getEmail(), _legacyEmail);
      expect(await service.fetchSerialNumbers(), <String>['1337']);
      expect(
        world.apiRequests().map((request) => request.headers['authorization']),
        everyElement('Bearer at-1'),
      );
      await expectLater(
        service.login('other@example.com', 'pw'),
        throwsStateError,
      );
      expect(
        world.apiRequests().where(
          (request) => request.url.path == '/support/api/login_test',
        ),
        isEmpty,
      );
    });

    test(
      'a cancelled sign-in leaves the legacy session and cache intact',
      () async {
        final world = _World(authorize: false);
        _seedLegacy(world);
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        final service = world.service();
        await service.initialize();

        final outcome = await service.signInWithDecent();

        expect(outcome, DecentSignInOutcome.cancelled);
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(await service.hasLinkedAccount(), isTrue);
        expect(
          service.usableRegisteredMachines.map((machine) => machine.serial),
          <String>['1337'],
        );
        await service.fetchSerialNumbers();
        expect(
          world.apiRequests().single.headers['authorization'],
          startsWith('Basic '),
        );
      },
    );

    test(
      'a same-email account with a different stable ID is not migrated',
      () async {
        final world = _World();
        world.bearerAccountId = 'acct-2';
        world.legacyAccountId = 'acct-1';
        _seedLegacy(world);
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        final service = world.service();
        await service.initialize();

        final outcome = await service.signInWithDecent();

        expect(outcome, DecentSignInOutcome.differentAccount);
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(world.store.values['oauth_registered_machines'], isNull);
        expect(
          service.usableRegisteredMachines.map((machine) => machine.serial),
          <String>['1337'],
        );
      },
    );

    test('an unverifiable legacy identity fails closed', () async {
      final world = _World();
      world.legacyIdentityStatus = 500;
      _seedLegacy(world);
      final service = world.service();
      await service.initialize();

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.identityUnverifiable);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(await service.hasLinkedAccount(), isTrue);
    });

    test('a whitespace-different stable ID is not migrated', () async {
      final world = _World();
      world.bearerAccountId = ' ${world.legacyAccountId}';
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.differentAccount);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(world.store.values[kDecentOAuthMachinesStoreKey], isNull);
      expect(world.store.values['registered_machines'], isNotNull);
    });

    for (final failure in const <String>['unreadable', 'partial']) {
      test(
        'a $failure legacy credential is never treated as unlinked',
        () async {
          final world = _World();
          _seedLegacy(world);
          _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
          if (failure == 'unreadable') {
            world.store.failingReadKey = 'password';
          } else {
            world.store.values.remove('password');
          }
          final service = world.service();
          await service.initialize();

          final outcome = await service.signInWithDecent();

          expect(outcome, DecentSignInOutcome.identityUnverifiable);
          expect(world.store.values['email'], _legacyEmail);
          expect(
            world.store.values['password'],
            failure == 'unreadable' ? _legacyPassword : isNull,
          );
          expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
          expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
          expect(world.store.values['registered_machines'], isNotNull);
          expect(
            world.apiRequests().where(
              (request) => request.url.path == '/support/api/login_test',
            ),
            isEmpty,
            reason: 'an unreadable credential cannot verify any identity',
          );
        },
      );
    }

    test('the same verified identity migrates state and retires the legacy '
        'credential', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      _seedLegacyMappings(world, <Map<String, String>>[
        <String, String>{
          'transportType': 'ble',
          'deviceId': 'AA:BB:CC',
          'serial': '1337',
        },
      ]);
      final service = world.service();
      await service.initialize();
      expect(await service.legacyAccountMigratable(), isTrue);

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.migratedLegacyAccount);
      expect(world.store.values['email'], isNull);
      expect(world.store.values['password'], isNull);
      expect(world.store.values['registered_machines'], isNull);
      expect(world.store.values['identity_mappings'], isNull);
      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNotNull);
      expect(
        world.store.values[kDecentOAuthMachinesStoreKey],
        contains('acct-1'),
      );
      expect(await service.legacyAccountMigratable(), isFalse);
      expect(
        (await service.lookupMapping(
          transportType: 'ble',
          deviceId: 'AA:BB:CC',
        ))?.serial,
        '1337',
      );

      final restarted = world.fork()..snStatus = 500;
      final restartedService = restarted.service();
      await restartedService.initialize();

      expect(await restartedService.hasLinkedAccount(), isTrue);
      expect(
        restartedService.usableRegisteredMachines.map(
          (machine) => machine.serial,
        ),
        <String>['1337'],
      );
      expect(
        (await restartedService.lookupMapping(
          transportType: 'ble',
          deviceId: 'AA:BB:CC',
        ))?.serial,
        '1337',
      );
    });

    test('a failed install keeps the legacy session usable', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();
      world.store.corruptSessionReadBack = true;

      await expectLater(
        service.signInWithDecent(),
        _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(world.store.values['oauth_registered_machines'], isNull);
      expect(await service.hasLinkedAccount(), isTrue);
      await service.fetchSerialNumbers();
      expect(
        world.apiRequests().last.headers['authorization'],
        startsWith('Basic '),
      );
    });

    for (final throwing in <bool>[false, true]) {
      test(
        'an install whose acknowledgement ${throwing ? 'throws' : 'is '
                  'corrupted'} keeps the legacy account across a restart',
        () async {
          final world = _World();
          _seedLegacy(world);
          _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
          final service = world.service();
          await service.initialize();
          expect(await service.legacyAccountMigratable(), isTrue);
          world.store.sessionReadBackFaults = 1;
          world.store.sessionReadBackThrows = throwing;

          await expectLater(
            service.signInWithDecent(),
            _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
          );

          final restarted = world.fork();
          final restartedService = restarted.service();
          await restartedService.initialize();

          expect(
            restarted.store.values[kDecentOAuthSessionStoreKey],
            _noInstalledSession,
          );
          expect(restarted.store.values[kDecentLegacyRetiredStoreKey], isNull);
          expect(
            restarted.provider.snapshot.state,
            DecentOAuthSessionState.absent,
          );
          expect(await restartedService.legacyAccountMigratable(), isTrue);
          expect(await restartedService.hasLinkedAccount(), isTrue);
          expect(
            restartedService.usableRegisteredMachines.map(
              (machine) => machine.serial,
            ),
            <String>['1337'],
          );
          await restartedService.fetchSerialNumbers();
          expect(
            restarted.apiRequests().last.headers['authorization'],
            startsWith('Basic '),
          );

          expect(
            world.store.values[kDecentOAuthSessionStoreKey],
            _noInstalledSession,
          );
          expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
          expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
          expect(world.store.values['password'], _legacyPassword);
          expect(await service.hasLinkedAccount(), isTrue);
        },
      );
    }

    test('a different account needs an explicit switch and never reuses '
        'state', () async {
      final world = _World();
      world.bearerAccountId = 'acct-2';
      world.snBody = '9999 DE-DE1PRO220V7-00533';
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();

      expect(
        await service.signInWithDecent(),
        DecentSignInOutcome.differentAccount,
      );
      final outcome = await service.signInWithDecent(switchAccount: true);

      expect(outcome, DecentSignInOutcome.signedIn);
      expect(world.store.values['email'], isNull);
      expect(world.store.values['password'], isNull);
      expect(world.store.values['registered_machines'], isNull);
      expect(
        world.store.values[kDecentOAuthMachinesStoreKey],
        isNot(contains('1337')),
      );
      await service.accountReady;
      expect(
        service.usableRegisteredMachines.map((machine) => machine.serial),
        <String>['9999'],
      );
    });

    test(
      'migration eligibility needs OAuth and a linked legacy account',
      () async {
        final legacyOnly = DecentAccountService(
          httpClient: MockClient((request) async => http.Response('', 200)),
          credentialStore: _MemoryStore(<String, String>{
            'email': _legacyEmail,
            'password': _legacyPassword,
          }),
          baseUrl: _base,
        );
        expect(legacyOnly.oauthEnabled, isFalse);
        expect(await legacyOnly.legacyAccountMigratable(), isFalse);

        final world = _World();
        final service = world.service();
        await service.initialize();
        expect(await service.legacyAccountMigratable(), isFalse);
        _seedLegacy(world);
        expect(await service.legacyAccountMigratable(), isTrue);
      },
    );

    test(
      'a reauthenticated session for the same ID keeps its own caches',
      () async {
        final world = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: jsonEncode(<String, Object?>{
              'v': 1,
              'state': 'reauthenticationRequired',
              'reason': 'rejected',
              'accountId': 'acct-1',
            }),
            kDecentOAuthMachinesStoreKey: jsonEncode(<String, Object?>{
              'account': 'acct-1',
              'machines': <Map<String, String>>[_singleMachine()],
            }),
          },
        );
        world.snStatus = 500;
        final service = world.service();
        await service.initialize();
        expect(service.usableRegisteredMachines, isEmpty);

        final outcome = await service.signInWithDecent();

        expect(outcome, DecentSignInOutcome.signedIn);
        expect(
          service.usableRegisteredMachines.map((machine) => machine.serial),
          <String>['1337'],
        );
        expect(
          world.store.values[kDecentOAuthMachinesStoreKey],
          contains('acct-1'),
        );
      },
    );
  });

  group('retired credential authority', () {
    List<String> basicRequests(_World world) => world
        .apiRequests()
        .where(
          (request) =>
              (request.headers['authorization'] ?? '').startsWith('Basic '),
        )
        .map(
          (request) =>
              '${request.method} ${request.url} '
              '${request.headers['authorization']}',
        )
        .toList();

    test(
      'a reauthentication succeeds while the retired credential is rejected',
      () async {
        final world = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: jsonEncode(<String, Object?>{
              'v': 1,
              'state': 'reauthenticationRequired',
              'reason': 'rejected',
              'accountId': 'acct-1',
            }),
            kDecentLegacyRetiredStoreKey: '1',
            'email': _legacyEmail,
            'password': _legacyPassword,
          },
        );
        world.legacyIdentityStatus = 500;
        world.store.failingDeleteKeys.addAll(const <String>[
          'email',
          'password',
        ]);
        final service = world.service();
        await service.initialize();

        final outcome = await service.signInWithDecent();

        expect(outcome, DecentSignInOutcome.signedInWithPendingLegacyCleanup);
        expect(
          basicRequests(world),
          isEmpty,
          reason: 'the retired credential stays unread and undispatched',
        );
        expect(
          world.apiRequests().map(
            (request) => request.headers['authorization'],
          ),
          everyElement(startsWith('Bearer ')),
        );
        expect(world.provider.snapshot.state, DecentOAuthSessionState.active);
        expect(world.store.values['password'], _legacyPassword);
      },
    );

    test('a pending guard never reads or dispatches the credential', () async {
      final world = _World(
        stored: <String, String>{
          kDecentLegacyRetiredStoreKey: kDecentLegacyRetirementPendingRecord,
          'email': _legacyEmail,
          'password': _legacyPassword,
        },
      );
      world.legacyIdentityStatus = 500;
      final service = world.service();
      await service.initialize();

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.signedIn);
      expect(basicRequests(world), isEmpty);
      expect(world.store.values[kDecentOAuthMachinesStoreKey], isNull);
      expect(world.store.values['email'], isNull);
      expect(world.store.values['password'], isNull);
    });

    test('an unreadable marker never dispatches the credential', () async {
      final world = _World();
      _seedLegacy(world);
      world.store.failingReadKey = kDecentLegacyRetiredStoreKey;
      world.legacyIdentityStatus = 500;
      final service = world.service();
      await service.initialize();

      await expectLater(
        service.signInWithDecent(),
        _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(world.apiRequests(), isNotEmpty);
      expect(
        basicRequests(world),
        isEmpty,
        reason: 'the unreadable marker refuses before any Basic proof',
      );
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
    });

    test(
      'an explicit switch never rebinds a credential whose deletes failed',
      () async {
        final world = _World();
        _seedLegacy(world);
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        final service = world.service();
        await service.initialize();
        expect(
          await service.signInWithDecent(),
          DecentSignInOutcome.migratedLegacyAccount,
        );

        _seedLegacy(world);
        world.bearerAccountId = 'acct-2';
        world.snStatus = 500;
        world.store.failingDeleteKeys.addAll(const <String>[
          'email',
          'password',
          kDecentOAuthMachinesStoreKey,
          kDecentOAuthMappingsStoreKey,
        ]);
        final before = world.requests.length;

        final outcome = await service.signInWithDecent(switchAccount: true);

        expect(outcome, DecentSignInOutcome.signedInWithPendingLegacyCleanup);
        expect(
          world.requests
              .skip(before)
              .where(
                (request) =>
                    request.url.path.startsWith('/support/api') &&
                    (request.headers['authorization'] ?? '').startsWith(
                      'Basic ',
                    ),
              )
              .map((request) => request.url.toString()),
          isEmpty,
          reason: 'a retired credential can never prove an identity again',
        );
        expect(world.store.values['password'], _legacyPassword);
        expect(service.usableRegisteredMachines, isEmpty);
        expect(
          world.store.values[kDecentOAuthMachinesStoreKey],
          isNot(contains('acct-2')),
          reason: 'the stale cache of the previous identity stays its own',
        );
      },
    );
  });

  group('cache identity binding', () {
    test(
      'a machine cache of a whitespace-different id is never adopted',
      () async {
        final world = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: _activeSession('acct-1'),
            kDecentOAuthMachinesStoreKey: jsonEncode(<String, Object?>{
              'account': ' acct-1',
              'machines': <Map<String, String>>[_singleMachine()],
            }),
          },
        );
        world.snStatus = 500;
        world.store.failingDeleteKeys.add(kDecentOAuthMachinesStoreKey);
        final service = world.service();
        await service.initialize();

        expect(service.usableRegisteredMachines, isEmpty);
        expect(
          world.store.values[kDecentOAuthMachinesStoreKey],
          contains('1337'),
          reason: 'the entry survived a failed delete and stayed unadopted',
        );
      },
    );

    test(
      'a mapping cache of a whitespace-different id is never adopted',
      () async {
        final world = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: _activeSession('acct-1'),
            kDecentOAuthMappingsStoreKey: jsonEncode(<String, Object?>{
              'account': ' acct-1',
              'mappings': <Map<String, String>>[
                <String, String>{
                  'transportType': 'ble',
                  'deviceId': 'AA:BB:CC',
                  'serial': '1337',
                },
              ],
            }),
          },
        );
        final service = world.service();
        await service.initialize();
        await service.accountReady;

        expect(
          service.usableRegisteredMachines.map((machine) => machine.serial),
          <String>['1337'],
        );
        expect(
          await service.lookupMapping(
            transportType: 'ble',
            deviceId: 'AA:BB:CC',
          ),
          isNull,
        );
        expect(
          world.store.values[kDecentOAuthMappingsStoreKey],
          contains('AA:BB:CC'),
          reason: 'the entry survived and stayed unadopted',
        );
      },
    );

    test('a legacy cache still matches a differently written email', () async {
      final world = _World(
        stored: <String, String>{
          'email': 'Owner@Example.com',
          'password': _legacyPassword,
          'registered_machines': jsonEncode(<String, Object?>{
            'account': '  owner@example.com  ',
            'machines': <Map<String, String>>[_singleMachine()],
          }),
        },
      );
      world.snStatus = 500;
      final service = world.service();
      await service.initialize();

      expect(
        service.usableRegisteredMachines.map((machine) => machine.serial),
        <String>['1337'],
      );
    });
  });

  group('migration staging authority', () {
    test('surviving retired legacy state is never staged', () async {
      final world = _World(
        stored: <String, String>{
          kDecentLegacyRetiredStoreKey: '1',
          'email': _legacyEmail,
          'password': _legacyPassword,
        },
      );
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      _seedLegacyMappings(world, <Map<String, String>>[
        <String, String>{
          'transportType': 'ble',
          'deviceId': 'AA:BB:CC',
          'serial': '1337',
        },
      ]);
      world.snStatus = 500;
      world.store.failingDeleteKeys.addAll(const <String>[
        'email',
        'password',
        'registered_machines',
        'identity_mappings',
      ]);
      final service = world.service();
      await service.initialize();

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.signedInWithPendingLegacyCleanup);
      expect(world.store.values[kDecentOAuthMachinesStoreKey], isNull);
      expect(world.store.values[kDecentOAuthMappingsStoreKey], isNull);
      expect(
        world.store.operations,
        isNot(contains('write:$kDecentOAuthMachinesStoreKey')),
        reason: 'unverified legacy remnants are never relabelled',
      );
      expect(service.usableRegisteredMachines, isEmpty);
    });

    test(
      'an existing OAuth link is never relabelled from legacy state',
      () async {
        final world = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: jsonEncode(<String, Object?>{
              'v': 1,
              'state': 'reauthenticationRequired',
              'reason': 'rejected',
              'accountId': 'acct-1',
            }),
            kDecentOAuthMachinesStoreKey: jsonEncode(<String, Object?>{
              'account': 'acct-1',
              'machines': <Map<String, String>>[
                <String, String>{
                  'serial': '2222',
                  'sku': 'DE-DE1220V-00002',
                  'model': 'DE1',
                },
              ],
            }),
            'email': _legacyEmail,
            'password': _legacyPassword,
          },
        );
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        world.snStatus = 500;
        final service = world.service();
        await service.initialize();

        final outcome = await service.signInWithDecent();

        expect(outcome, DecentSignInOutcome.signedIn);
        expect(
          world.apiRequests().where(
            (request) =>
                (request.headers['authorization'] ?? '').startsWith('Basic '),
          ),
          isEmpty,
        );
        expect(
          world.store.operations,
          isNot(contains('write:$kDecentOAuthMachinesStoreKey')),
          reason: 'its own cache is authoritative for an existing OAuth link',
        );
        expect(
          service.usableRegisteredMachines.map((machine) => machine.serial),
          <String>['2222'],
        );
      },
    );

    test('a cancelled staging is withdrawn and never published', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      _seedLegacyMappings(world, <Map<String, String>>[
        <String, String>{
          'transportType': 'ble',
          'deviceId': 'AA:BB:CC',
          'serial': '1337',
        },
      ]);
      world.snStatus = 500;
      final service = world.service();
      await service.initialize();
      final gate = Completer<void>();
      world.store.writeGate = gate;
      world.store.gatedWriteKey = kDecentOAuthMachinesStoreKey;
      world.store.writeStarted = Completer<void>();

      final pending = service.signInWithDecent();
      await world.store.writeStarted!.future;

      service.cancelDecentSignIn();
      gate.complete();

      expect(await pending, DecentSignInOutcome.cancelled);
      expect(world.store.values[kDecentOAuthMachinesStoreKey], isNull);
      expect(world.store.values[kDecentOAuthMappingsStoreKey], isNull);
      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(await service.hasLinkedAccount(), isTrue);

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.migratedLegacyAccount);
      expect(
        world.store.values[kDecentOAuthMachinesStoreKey],
        contains('1337'),
      );
      expect(
        (await service.lookupMapping(
          transportType: 'ble',
          deviceId: 'AA:BB:CC',
        ))?.serial,
        '1337',
      );
    });
  });

  group('no legacy fallback', () {
    for (final stored in <String>[
      jsonEncode(<String, Object?>{
        'v': 1,
        'state': 'reauthenticationRequired',
        'reason': 'rejected',
        'accountId': 'acct-1',
      }),
      jsonEncode(<String, Object?>{
        'v': 1,
        'state': 'signedOut',
        'accountId': 'acct-1',
      }),
      '{not json',
    ]) {
      test('a surviving legacy credential is unusable while the stored '
          'session is $stored', () async {
        final world = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: stored,
            'email': _legacyEmail,
            'password': _legacyPassword,
          },
        );
        final service = world.service();
        await service.initialize();

        expect(await service.hasLinkedAccount(), isFalse);
        expect(await service.isLoggedIn(), isFalse);
        expect(await service.getEmail(), isNull);
        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.unauthenticated,
        );
        await expectLater(service.fetchSerialNumbers(), throwsA(anything));
        expect(world.apiRequests(), isEmpty);
      });
    }
  });

  group('logout', () {
    test('logout clears the durable session, credentials and caches', () async {
      final world = _World();
      _seedLegacy(world);
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      expect(world.store.values[kDecentOAuthMachinesStoreKey], isNotNull);

      await service.logout();

      expect(world.provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        contains('signedOut'),
      );
      expect(world.store.values['email'], isNull);
      expect(world.store.values['password'], isNull);
      expect(world.store.values[kDecentOAuthMachinesStoreKey], isNull);
      expect(await service.hasLinkedAccount(), isFalse);
      expect(await service.isAuthKnownInvalid(), isTrue);
      expect(service.usableRegisteredMachines, isEmpty);

      final before = world.requests.length;
      await expectLater(service.fetchSerialNumbers(), throwsStateError);
      expect(world.requests, hasLength(before));
    });

    test('logout reports failure when a credential cannot be removed but '
        'still fences every use', () async {
      final world = _World();
      _seedLegacy(world);
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      world.store.failingDeleteKey = 'password';

      await expectLater(service.logout(), throwsStateError);

      expect(world.provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(await service.hasLinkedAccount(), isFalse);

      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();
      expect(await restartedService.hasLinkedAccount(), isFalse);
      await expectLater(
        restartedService.fetchSerialNumbers(),
        throwsStateError,
      );
      expect(restarted.apiRequests(), isEmpty);
    });

    test('an offline unlink stays locally effective', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      final offline = http.ClientException('offline');
      final revocations = <http.Request>[];
      final client = DecentOAuthClient(
        httpClient: MockClient((request) async {
          if (request.url.toString() == _logoutUrl) {
            revocations.add(request);
            throw offline;
          }
          return world._handle(request);
        }),
        browserAdapter: world.browser,
        redirectUri: _redirect,
      );
      final provider = DecentOAuthSessionProvider(
        client: client,
        credentialStore: world.store,
      );
      final offlineService = DecentAccountService(
        httpClient: MockClient(world._handle),
        credentialStore: world.store,
        baseUrl: _base,
        oauthClient: client,
        oauthSessionProvider: provider,
      );
      await provider.load();

      await offlineService.logout();

      expect(revocations, hasLength(1));
      expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(await offlineService.hasLinkedAccount(), isFalse);
      await expectLater(offlineService.fetchSerialNumbers(), throwsStateError);
    });

    test(
      'logout retires local state while revocation is outstanding',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        final hold = Completer<void>();
        final started = Completer<void>();
        world.logoutHold = hold;
        world.logoutStarted = started;

        final pending = service.logout();
        await started.future;

        expect(await service.hasLinkedAccount(), isFalse);
        expect(await service.isAuthKnownInvalid(), isTrue);
        expect(world.store.values['password'], isNull);
        await service.logout().timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw StateError(
            'logout queued behind an outstanding revocation',
          ),
        );

        hold.complete();
        await pending;
      },
    );

    test('a response that lands after logout is never published', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      world.snGate = Completer<void>();

      final pending = service.fetchSerialNumbers();
      await pumpEventQueue();
      await service.logout();
      world.snGate!.complete();

      await expectLater(pending, throwsA(anything));
      expect(world.store.values[kDecentOAuthMachinesStoreKey], isNull);
      expect(service.usableRegisteredMachines, isEmpty);
    });
  });

  group('shared-device unlink', () {
    Uri authorizationTarget(Uri launched) {
      final supportHop = Uri.parse(launched.queryParameters['dest']!);
      return Uri.parse(supportHop.queryParameters['dest']!);
    }

    test(
      'linking after unlink requires fresh browser authentication',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        expect(
          world.browser.lastAuthorizationUri!.path,
          '/support/oauth2/authorize',
        );

        await service.logout();
        final outcome = await service.signInWithDecent();

        expect(outcome, DecentSignInOutcome.signedIn);
        final launched = world.browser.lastAuthorizationUri!;
        expect(launched.path, '/support/login');
        expect(launched.queryParameters['reset'], '1');
        final target = authorizationTarget(launched);
        expect(target.path, '/support/oauth2/authorize');
        expect(target.queryParameters['client_id'], 'decaid');
        expect(target.queryParameters['redirect_uri'], _redirect.toString());
      },
    );

    test('a linked session keeps linking without the reset', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();

      await service.signInWithDecent();

      final launched = world.browser.lastAuthorizationUri!;
      expect(launched.path, '/support/oauth2/authorize');
      expect(launched.queryParameters.containsKey('reset'), isFalse);
    });

    test('a cancelled fresh sign-in keeps requiring it', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.logout();

      world.browser.authorize = false;
      expect(await service.signInWithDecent(), DecentSignInOutcome.cancelled);
      expect(world.provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(await service.hasLinkedAccount(), isFalse);

      world.browser.authorize = true;
      await service.signInWithDecent();
      expect(world.browser.lastAuthorizationUri!.path, '/support/login');
      expect(world.browser.lastAuthorizationUri!.queryParameters['reset'], '1');
    });

    test(
      'unlink without a browser still requires fresh authentication',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        world.browser.signOutResult = false;
        world.browser.signOutFailure = StateError('offline');

        await service.logout();
        expect(
          await service.openWebsiteSignOut(),
          DecentWebsiteSignOut.unavailable,
        );
        await service.signInWithDecent();

        expect(world.browser.lastAuthorizationUri!.path, '/support/login');
      },
    );

    test('the requirement survives a restart', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.logout();

      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();
      expect(
        restarted.provider.snapshot.state,
        DecentOAuthSessionState.signedOut,
      );

      await restartedService.signInWithDecent();

      final launched = restarted.browser.lastAuthorizationUri!;
      expect(launched.path, '/support/login');
      expect(launched.queryParameters['reset'], '1');
      expect(authorizationTarget(launched).path, '/support/oauth2/authorize');
    });

    test('a refused tombstone still requires fresh authentication after a '
        'restart', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      world.browser.signOutResult = false;
      world.browser.signOutFailure = StateError('offline');
      world.store.stateWriteSteps['signedOut'] = <String>['before'];

      await service.logout();

      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(
        world.store.values[kDecentOAuthQuarantineStoreKey],
        kDecentOAuthSignedOutStoreRecord,
      );
      expect(world.provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(await service.hasLinkedAccount(), isFalse);
      expect(
        await service.openWebsiteSignOut(),
        DecentWebsiteSignOut.unavailable,
      );

      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();
      expect(await restartedService.hasLinkedAccount(), isFalse);
      expect(
        restarted.provider.snapshot.state,
        DecentOAuthSessionState.signedOut,
      );

      final outcome = await restartedService.signInWithDecent();

      expect(outcome, DecentSignInOutcome.signedIn);
      final launched = restarted.browser.lastAuthorizationUri!;
      expect(
        launched.path,
        '/support/login',
        reason:
            'a cold start after a local unlink must not reuse the previous '
            'website session',
      );
      expect(launched.queryParameters['reset'], '1');
      final target = authorizationTarget(launched);
      expect(target.path, '/support/oauth2/authorize');
      expect(target.queryParameters['client_id'], 'decaid');
      expect(target.queryParameters['redirect_uri'], _redirect.toString());
      expect(restarted.store.values[kDecentOAuthQuarantineStoreKey], isNull);
      expect(restarted.provider.snapshot.state, DecentOAuthSessionState.active);
      expect(await restartedService.hasLinkedAccount(), isTrue);
    });

    test('logout never launches a browser on its own', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();

      await service.logout();

      expect(world.browser.signOutUris, isEmpty);
      expect(world.provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(await service.hasLinkedAccount(), isFalse);
    });

    test('the interactive sign-out opens the approved page', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();

      await service.logout();
      final result = await service.openWebsiteSignOut();

      expect(result, DecentWebsiteSignOut.opened);
      expect(
        world.browser.signOutUris.single.toString(),
        'https://decentespresso.com/support/logout',
      );
      expect(world.provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(await service.hasLinkedAccount(), isFalse);
    });

    test('a browser that refused the page can be asked again', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      world.browser.signOutResult = false;

      await service.logout();
      expect(
        await service.openWebsiteSignOut(),
        DecentWebsiteSignOut.unavailable,
      );
      expect(await service.hasLinkedAccount(), isFalse);

      world.browser.signOutResult = true;
      expect(await service.openWebsiteSignOut(), DecentWebsiteSignOut.opened);
      expect(world.browser.signOutUris, hasLength(2));
    });

    test('a legacy install has no website session to end', () async {
      final world = _World();
      _seedLegacy(world);
      final service = _gateOffFor(world);
      await service.initialize();

      await service.logout();

      expect(
        await service.openWebsiteSignOut(),
        DecentWebsiteSignOut.notNeeded,
      );
      expect(world.browser.signOutUris, isEmpty);
    });
  });

  group('verified account status', () {
    test(
      'status verification confirms the enrolled identity upstream',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        final before = world.apiRequests().length;

        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.authenticated,
        );
        expect(await service.verifyStoredCredentials(), isTrue);

        final verified = world
            .apiRequests()
            .skip(before)
            .where((request) => request.url.path == '/support/api/account')
            .toList();
        expect(verified, isNotEmpty);
        expect(verified.first.method, 'GET');
        expect(verified.first.headers['authorization'], 'Bearer at-1');
        expect(
          world.apiRequests().map(
            (request) => request.headers['authorization'],
          ),
          everyElement(startsWith('Bearer ')),
        );
      },
    );

    test(
      'a credential that is present but unverified is not authenticated',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        world.bearerAccountId = '';

        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.unauthenticated,
        );
        expect(await service.verifyStoredCredentials(), isFalse);
        expect(service.usableRegisteredMachines, isEmpty);
      },
    );

    test('a different upstream identity fails closed', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      expect(
        service.usableRegisteredMachines.map((machine) => machine.serial),
        <String>['1337'],
      );
      world.bearerAccountId = 'acct-2';

      expect(
        await service.verifyStoredCredentialsStatus(),
        DecentAccountStatus.unauthenticated,
      );
      expect(await service.verifyStoredCredentials(), isFalse);
      expect(service.usableRegisteredMachines, isEmpty);
    });

    test(
      'a transport failure is indeterminate and keeps the machine cache',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        world.bearerIdentityStatus = 503;

        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.indeterminate,
        );
        expect(
          service.usableRegisteredMachines.map((machine) => machine.serial),
          <String>['1337'],
        );
        expect(world.provider.snapshot.state, DecentOAuthSessionState.active);
      },
    );

    test('a rejected session needs interactive sign-in', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      world.bearerIdentityStatus = 401;

      expect(
        await service.verifyStoredCredentialsStatus(),
        DecentAccountStatus.unauthenticated,
      );
      expect(
        world.provider.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );
      expect(
        world.provider.snapshot.reauthenticationReason,
        DecentOAuthReauthenticationReason.rejected,
      );
      expect(await service.hasLinkedAccount(), isFalse);
      expect(await service.isLoggedIn(), isFalse);
    });
  });

  group('identity authority', () {
    test(
      'a different verified identity invalidates the session and its consumers',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        expect(world.provider.snapshot.identity?.accountId, 'acct-1');

        var notified = 0;
        final subscription = service.identityAuthorityChanges.listen(
          (_) => notified++,
        );
        world.bearerAccountId = 'acct-2';
        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.unauthenticated,
        );
        expect(notified, greaterThan(0));
        await subscription.cancel();

        expect(
          world.provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          world.provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.rejected,
        );
        expect(world.provider.snapshot.hasSession, isFalse);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('reauthenticationRequired'),
        );
        expect(await service.hasLinkedAccount(), isFalse);
        expect(await service.isLoggedIn(), isFalse);
        expect(await service.isAuthKnownInvalid(), isTrue);
        expect(await service.getEmail(), isNull);
        expect(service.usableRegisteredMachines, isEmpty);

        final before = world.apiRequests().length;
        await expectLater(
          service.fetchRegisteredMachines(),
          _throwsOAuthSession(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        await expectLater(
          service.sendAccountRequest(
            () => http.Request('GET', Uri.parse('$_api/shot_upload')),
          ),
          _throwsOAuthSession(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        await expectLater(
          service.sendSupportMessage(subject: 'shot', body: 'body'),
          throwsStateError,
        );
        expect(world.apiRequests(), hasLength(before));

        final restarted = world.fork();
        await restarted.provider.load();
        final restartedService = restarted.service();
        await restartedService.initialize();
        expect(await restartedService.isLoggedIn(), isFalse);
        expect(await restartedService.hasLinkedAccount(), isFalse);
        expect(restartedService.usableRegisteredMachines, isEmpty);
        await expectLater(
          restartedService.fetchSerialNumbers(),
          _throwsOAuthSession(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
      },
    );

    test(
      'a missing or malformed stable identifier invalidates the session',
      () async {
        const bodies = <String>[
          '{"account_id":"","email":"owner@example.com"}',
          '{"email":"owner@example.com"}',
          '{"account_id":42}',
          'not json',
        ];

        for (final body in bodies) {
          final world = _World();
          final service = world.service();
          await service.initialize();
          await service.signInWithDecent();
          await service.accountReady;
          world.bearerIdentityRaw = body;

          expect(
            await service.verifyStoredCredentialsStatus(),
            DecentAccountStatus.unauthenticated,
            reason: body,
          );
          expect(
            world.provider.snapshot.state,
            DecentOAuthSessionState.reauthenticationRequired,
            reason: body,
          );
          expect(
            world.store.values[kDecentOAuthSessionStoreKey],
            contains('reauthenticationRequired'),
            reason: body,
          );
          expect(await service.isLoggedIn(), isFalse, reason: body);
        }
      },
    );

    test('an explicit identity rejection invalidates the session', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      world.bearerIdentityStatus = 403;

      expect(
        await service.verifyStoredCredentialsStatus(),
        DecentAccountStatus.unauthenticated,
      );
      expect(
        world.provider.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        contains('reauthenticationRequired'),
      );
      expect(await service.isLoggedIn(), isFalse);
      expect(await service.hasLinkedAccount(), isFalse);
    });

    test(
      'a temporary failure keeps the session usable across retries',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        world.bearerIdentityStatus = 503;

        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.indeterminate,
        );
        expect(world.provider.snapshot.state, DecentOAuthSessionState.active);
        expect(
          service.usableRegisteredMachines.map((machine) => machine.serial),
          <String>['1337'],
        );

        world.bearerIdentityStatus = 200;
        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.authenticated,
        );
        expect(await service.isLoggedIn(), isTrue);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('"state":"active"'),
        );
      },
    );

    test(
      'a stale identity reply never invalidates the successor session',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;

        world.bearerAccountId = 'acct-2';
        world.bearerIdentityStarted = Completer<void>();
        world.bearerIdentityHold = Completer<void>();
        final stale = service.verifyStoredCredentialsStatus();
        await world.bearerIdentityStarted!.future;

        world.bearerAccountId = 'acct-3';
        expect(
          await service.signInWithDecent(switchAccount: true),
          DecentSignInOutcome.signedIn,
        );
        world.bearerIdentityHold!.complete();

        expect(await stale, DecentAccountStatus.indeterminate);
        expect(world.provider.snapshot.state, DecentOAuthSessionState.active);
        expect(world.provider.snapshot.identity?.accountId, 'acct-3');
        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.authenticated,
        );
        expect(await service.isLoggedIn(), isTrue);
      },
    );

    test(
      'an identity change that cannot be marked durably leaves no session',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        world.store.failingWriteKey = kDecentOAuthSessionStoreKey;
        world.bearerAccountId = 'acct-2';

        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.unauthenticated,
        );
        expect(
          world.provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(await service.isLoggedIn(), isFalse);

        final restarted = world.fork();
        await restarted.provider.load();
        final restartedService = restarted.service();
        await restartedService.initialize();
        expect(await restartedService.isLoggedIn(), isFalse);
        await expectLater(
          restartedService.fetchSerialNumbers(),
          throwsStateError,
        );
      },
    );

    test(
      'a session that cannot be invalidated durably is still refused',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        world.store.failingWriteKey = kDecentOAuthSessionStoreKey;
        world.store.failingDeleteKey = kDecentOAuthSessionStoreKey;
        world.bearerAccountId = 'acct-2';

        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.unauthenticated,
        );
        expect(
          world.provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(await service.isLoggedIn(), isFalse);
        expect(await service.isAuthKnownInvalid(), isTrue);
        expect(service.usableRegisteredMachines, isEmpty);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('"state":"active"'),
        );
      },
    );
  });

  group('terminal send outcomes', () {
    test(
      'a rejected refresh withdraws authority as the request seam answers',
      () async {
        var now = DateTime.utc(2026, 1, 1, 12);
        await withClock(Clock(() => now), () async {
          final world = _World(
            stored: <String, String>{
              kDecentOAuthSessionStoreKey: _activeSession('acct-1'),
            },
          );
          final service = world.service();
          await service.initialize();
          await service.accountReady;
          expect(
            service.usableRegisteredMachines.map((machine) => machine.serial),
            <String>['1337'],
          );

          var notified = 0;
          final subscription = service.identityAuthorityChanges.listen(
            (_) => notified++,
          );
          final generation = service.authenticationGeneration;
          final requestsBefore = world.apiRequests().length;
          now = now.add(const Duration(hours: 2));
          world.tokenStatus = 400;

          await expectLater(
            service.sendAccountRequest(
              () => http.Request('POST', Uri.parse('$_api/shot_upload')),
            ),
            _throwsOAuthSession(
              DecentOAuthSessionErrorKind.reauthenticationRequired,
            ),
          );
          await pumpEventQueue();

          expect(service.hasLinkedCredentials, isFalse);
          expect(service.hasUsableAccountCache, isFalse);
          expect(service.usableRegisteredMachines, isEmpty);
          expect(notified, 1);
          expect(service.authenticationGeneration, generation + 1);
          expect(world.tokenCalls, 1);
          expect(
            world.apiRequests(),
            hasLength(requestsBefore),
            reason: 'a rejected refresh dispatches no account request',
          );
          expect(world.provider.snapshot.hasSession, isFalse);
          expect(
            world.provider.snapshot.reauthenticationReason,
            DecentOAuthReauthenticationReason.rejected,
          );
          expect(
            world.store.values[kDecentOAuthSessionStoreKey],
            allOf(
              contains('reauthenticationRequired'),
              isNot(contains('at-1')),
              isNot(contains('rt-1')),
            ),
          );

          expect(await service.hasLinkedAccount(), isFalse);
          expect(await service.isLoggedIn(), isFalse);
          expect(await service.getEmail(), isNull);
          expect(notified, 1);
          expect(service.authenticationGeneration, generation + 1);
          await subscription.cancel();
        });
      },
    );

    test(
      'a final retry 401 withdraws authority and keeps its own result',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        await service.accountReady;
        final snBefore = world
            .apiRequests()
            .where((request) => request.url.path == '/support/api/sn')
            .length;
        final tokensBefore = world.tokenCalls;

        var notified = 0;
        final subscription = service.identityAuthorityChanges.listen(
          (_) => notified++,
        );
        final generation = service.authenticationGeneration;
        world.snStatus = 401;

        final rejected = await service.sendAccountRequest(
          () => http.Request('GET', Uri.parse('$_api/sn')),
          replaySafe: true,
        );
        await pumpEventQueue();

        expect(rejected.statusCode, 401);
        expect(world.tokenCalls, tokensBefore + 1);
        expect(
          world.apiRequests().where(
            (request) => request.url.path == '/support/api/sn',
          ),
          hasLength(snBefore + 2),
        );
        expect(service.hasLinkedCredentials, isFalse);
        expect(service.hasUsableAccountCache, isFalse);
        expect(service.usableRegisteredMachines, isEmpty);
        expect(notified, 1);
        expect(service.authenticationGeneration, generation + 1);
        expect(
          world.provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.rejected,
        );
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          allOf(
            contains('reauthenticationRequired'),
            isNot(contains('at-1')),
            isNot(contains('rt-1')),
          ),
        );

        expect(await service.hasLinkedAccount(), isFalse);
        expect(await service.isLoggedIn(), isFalse);
        expect(await service.getEmail(), isNull);
        expect(notified, 1);

        final requests = world.apiRequests().length;
        await expectLater(
          service.fetchRegisteredMachines(),
          _throwsOAuthSession(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(world.apiRequests(), hasLength(requests));
        expect(world.tokenCalls, tokensBefore + 1);
        expect(notified, 1);
        await subscription.cancel();
      },
    );

    test(
      'a superseded refresh outcome never withdraws the successor session',
      () async {
        var now = DateTime.utc(2026, 1, 1, 12);
        await withClock(Clock(() => now), () async {
          final world = _World();
          final service = world.service();
          await service.initialize();
          await service.signInWithDecent();
          await service.accountReady;

          var notified = 0;

          now = now.add(const Duration(hours: 2));
          final hold = Completer<void>();
          world.tokenHold = hold;
          final stale = service.sendAccountRequest(
            () => http.Request('GET', Uri.parse('$_api/account')),
            replaySafe: true,
          );
          await pumpEventQueue();
          expect(world.tokenCalls, 2);
          world.tokenHold = null;

          expect(
            await service.signInWithDecent(),
            DecentSignInOutcome.signedIn,
          );
          await service.accountReady;
          final successorGeneration = service.authenticationGeneration;
          final subscription = service.identityAuthorityChanges.listen(
            (_) => notified++,
          );

          world.tokenStatus = 400;
          hold.complete();
          await expectLater(
            stale,
            _throwsOAuthSession(DecentOAuthSessionErrorKind.superseded),
          );
          await pumpEventQueue();

          expect(notified, 0);
          expect(service.authenticationGeneration, successorGeneration);
          expect(service.hasLinkedCredentials, isTrue);
          expect(
            service.usableRegisteredMachines.map((machine) => machine.serial),
            <String>['1337'],
          );
          expect(world.provider.snapshot.state, DecentOAuthSessionState.active);
          expect(world.provider.snapshot.identity?.accountId, 'acct-1');
          expect(
            world.store.values[kDecentOAuthSessionStoreKey],
            contains('"state":"active"'),
          );
          await subscription.cancel();
        });
      },
    );
  });

  group('quarantine', () {
    test('a logout that can neither write nor remove the stored session is '
        'quarantined for the next start', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      world.store.failingWriteKey = kDecentOAuthSessionStoreKey;
      world.store.failingDeleteKeys.add(kDecentOAuthSessionStoreKey);

      await expectLater(service.logout(), throwsA(anything));

      expect(world.provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(
        world.store.values[kDecentOAuthQuarantineStoreKey],
        kDecentOAuthQuarantineRecord,
      );
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        isNotNull,
        reason: 'physical removal of the old envelope is not claimed',
      );

      world.store.failingWriteKey = null;
      world.store.failingDeleteKeys.clear();
      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();

      expect(await restartedService.isLoggedIn(), isFalse);
      expect(await restartedService.hasLinkedAccount(), isFalse);
      expect(
        restarted.provider.snapshot.reauthenticationReason,
        DecentOAuthReauthenticationReason.unreadable,
      );
      await expectLater(
        restartedService.fetchSerialNumbers(),
        throwsA(anything),
      );
      expect(restarted.apiRequests(), isEmpty);
      expect(restarted.tokenCalls, 0);
    });

    test('a refused identity that can neither be written nor removed is '
        'quarantined for the next start', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      world.store.failingWriteKey = kDecentOAuthSessionStoreKey;
      world.store.failingDeleteKeys.add(kDecentOAuthSessionStoreKey);
      world.bearerAccountId = 'acct-2';

      expect(
        await service.verifyStoredCredentialsStatus(),
        DecentAccountStatus.unauthenticated,
      );
      expect(
        world.provider.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );
      expect(
        world.store.values[kDecentOAuthQuarantineStoreKey],
        kDecentOAuthQuarantineRecord,
      );
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        contains('"state":"active"'),
        reason: 'physical removal of the old envelope is not claimed',
      );

      world.store.failingWriteKey = null;
      world.store.failingDeleteKeys.clear();
      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();

      expect(await restartedService.isLoggedIn(), isFalse);
      expect(await restartedService.isAuthKnownInvalid(), isTrue);
      expect(
        restarted.provider.snapshot.reauthenticationReason,
        DecentOAuthReauthenticationReason.unreadable,
      );
      await expectLater(
        restartedService.fetchSerialNumbers(),
        throwsA(anything),
      );
      expect(restarted.apiRequests(), isEmpty);
      expect(restarted.tokenCalls, 0);
    });

    test(
      'a failed install that cannot be rolled back is quarantined, keeps the '
      'legacy guard and destroys nothing',
      () async {
        final world = _World();
        _seedLegacy(world);
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        final service = world.service();
        await service.initialize();
        world.store.stateWriteSteps['active'] = <String>['after'];
        world.store.stateWriteSteps['neverInstalled'] = <String>[
          'ok',
          'before',
        ];
        world.store.stateWriteSteps['reauthenticationRequired'] = <String>[
          'before',
        ];
        world.store.stagedDeleteAppliedThenFailed = true;
        world.store.failingDeleteKeys.add(kDecentOAuthSessionStoreKey);

        await expectLater(service.signInWithDecent(), throwsA(anything));

        expect(
          world.store.values[kDecentOAuthQuarantineStoreKey],
          kDecentOAuthQuarantineRecord,
        );
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(
          world.store.values[kDecentLegacyRetiredStoreKey],
          kDecentLegacyRetirementPendingRecord,
          reason: 'a quarantined install is not a completed retirement',
        );

        world.store.stateWriteSteps.clear();
        world.store.stagedDeleteAppliedThenFailed = false;
        world.store.failingDeleteKeys.clear();
        final restarted = world.fork();
        final restartedService = restarted.service();
        await restartedService.initialize();

        expect(await restartedService.isLoggedIn(), isFalse);
        expect(await restartedService.hasLinkedAccount(), isFalse);
        expect(
          restarted.store.values[kDecentLegacyRetiredStoreKey],
          kDecentLegacyRetirementPendingRecord,
        );
        expect(restarted.store.values['email'], _legacyEmail);
        expect(restarted.store.values['password'], _legacyPassword);
        expect(
          await restartedService.legacySignInAvailability(),
          DecentLegacySignInAvailability.retired,
        );
        await expectLater(
          restartedService.login(_legacyEmail, _legacyPassword),
          throwsA(anything),
        );
        expect(restarted.apiRequests(), isEmpty);
      },
    );

    test('an unreadable quarantine marker fails closed until a verified '
        're-sign-in replaces it', () async {
      final world = _World();
      _seedLegacy(world);
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      world.store.values[kDecentOAuthQuarantineStoreKey] =
          kDecentOAuthQuarantineRecord;
      world.store.failingReadKey = kDecentOAuthQuarantineStoreKey;

      final blocked = world.fork();
      blocked.store.failingReadKey = kDecentOAuthQuarantineStoreKey;
      final blockedService = blocked.service();
      await blockedService.initialize();

      expect(await blockedService.isLoggedIn(), isFalse);
      expect(await blockedService.hasLinkedAccount(), isFalse);
      await expectLater(blockedService.fetchSerialNumbers(), throwsA(anything));
      expect(blocked.apiRequests(), isEmpty);
      expect(blocked.tokenCalls, 0);

      final recovery = world.fork();
      final recoveryService = recovery.service();
      await recoveryService.initialize();
      expect(await recoveryService.isLoggedIn(), isFalse);

      expect(
        await recoveryService.signInWithDecent(),
        DecentSignInOutcome.signedIn,
      );
      expect(recovery.store.values[kDecentOAuthQuarantineStoreKey], isNull);

      final restarted = recovery.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();
      expect(await restartedService.isLoggedIn(), isTrue);
      expect(await restartedService.hasLinkedAccount(), isTrue);
      expect(restarted.store.values[kDecentOAuthQuarantineStoreKey], isNull);
    });
  });

  group('authenticated consumers', () {
    test('support email and app log upload use Bearer and are never replayed', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      world.supportStatus = 401;
      world.appLogStatus = 401;

      await expectLater(
        service.sendSupportMessage(subject: 'subject', body: 'body'),
        throwsA(anything),
      );
      final upload = await service.uploadAppLogs(
        '{}',
        isAllowed: () => true,
        timeout: const Duration(seconds: 5),
      );

      expect(upload.statusCode, 401);
      final email = world.apiRequests().where(
        (request) => request.url.path == '/support/api/email',
      );
      expect(email, hasLength(1));
      expect(email.single.headers['authorization'], 'Bearer at-1');
      final logs = world.apiRequests().where(
        (request) => request.url.path == '/support/api/applog_upload',
      );
      expect(logs, hasLength(1));
      expect(logs.single.headers['authorization'], startsWith('Bearer '));
      expect(logs.single.method, 'POST');
      // One code exchange plus at most one refresh; the rejected upload and the
      // rejected support message are never replayed with a fresh token.
      expect(world.tokenCalls, lessThanOrEqualTo(2));
      expect(
        world.requests.where(
          (request) => request.url.path == '/support/api/email',
        ),
        hasLength(1),
      );
    });

    test('a withdrawn permission blocks the request before dispatch', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();

      await expectLater(
        service.uploadAppLogs(
          '{}',
          isAllowed: () => false,
          timeout: const Duration(seconds: 5),
        ),
        throwsA(anything),
      );
      expect(
        world.apiRequests().where(
          (request) => request.url.path == '/support/api/applog_upload',
        ),
        isEmpty,
      );
    });

    test(
      'the app log deadline covers the renewal wait and aborts it',
      () async {
        final world = _World();
        final service = world.service();
        await service.initialize();
        await world.provider.install(
          DecentOAuthSession(
            tokens: OAuthTokenPair(
              accessToken: 'at-1',
              refreshToken: 'rt-1',
              expiresAt: clock.now().add(const Duration(seconds: 5)),
            ),
            identity: const DecentAccountIdentity(accountId: 'acct-1'),
          ),
        );
        world.tokenHold = Completer<void>();

        final upload = service.uploadAppLogs(
          '{}',
          isAllowed: () => true,
          timeout: const Duration(milliseconds: 50),
        );

        await expectLater(
          upload.timeout(
            const Duration(seconds: 5),
            onTimeout: () =>
                throw StateError('uploadAppLogs ignored its own deadline'),
          ),
          throwsA(
            isA<TimeoutException>().having(
              (error) => error.message,
              'message',
              'app log upload did not complete in time',
            ),
          ),
        );
        expect(
          world.requests.where(
            (request) => request.url.path == '/support/api/applog_upload',
          ),
          isEmpty,
          reason: 'a renewal that never completes must not dispatch the upload',
        );
      },
    );

    test('the app log upload is dispatched as an abortable request', () async {
      late _AbortAwareClient transport;
      final world = _World(
        clientWrapper: (inner) => transport = _AbortAwareClient(inner),
      );
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;

      final upload = await service.uploadAppLogs(
        '{}',
        isAllowed: () => true,
        timeout: const Duration(seconds: 5),
      );

      expect(upload.statusCode, 200);
      expect(
        transport.abortable.map((uri) => uri.path),
        contains('/support/api/applog_upload'),
      );
    });

    test('the support message is dispatched as an abortable request', () async {
      late _AbortAwareClient transport;
      final world = _World(
        clientWrapper: (inner) => transport = _AbortAwareClient(inner),
      );
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;

      final receipt = await service.sendSupportMessage(
        subject: 'subject',
        body: 'body',
        abortTrigger: Completer<void>().future,
      );

      expect(receipt.messageId, '55');
      expect(
        transport.abortable.map((uri) => uri.path),
        contains('/support/api/email'),
      );
    });

    test('an aborted support message is never dispatched', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      await service.accountReady;
      final before = world.requests.length;
      final abort = Completer<void>()..complete();

      await expectLater(
        service.sendSupportMessage(
          subject: 'subject',
          body: 'body',
          abortTrigger: abort.future,
        ),
        throwsA(anything),
      );
      expect(
        world.requests
            .skip(before)
            .where((request) => request.url.path == '/support/api/email'),
        isEmpty,
      );
    });

    test(
      'a rejected refresh never falls back to the legacy credential',
      () async {
        final world = _World();
        _seedLegacy(world);
        final service = world.service();
        await service.initialize();
        await service.signInWithDecent();
        world.store.values['email'] = _legacyEmail;
        world.store.values['password'] = _legacyPassword;
        world.store.values[kDecentOAuthSessionStoreKey] = jsonEncode(
          <String, Object?>{
            'v': 1,
            'state': 'reauthenticationRequired',
            'reason': 'rejected',
            'accountId': 'acct-1',
          },
        );
        final restarted = world.fork();
        final restartedService = restarted.service();
        await restartedService.initialize();

        await expectLater(
          restartedService.fetchSerialNumbers(),
          _throwsOAuthSession(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(restarted.apiRequests(), isEmpty);
      },
    );

    test('a machine error never quotes the authenticated response', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      world.snStatus = 500;
      world.snErrorBody = 'token=at-1 owner@example.com';

      await expectLater(
        service.fetchSerialNumbers(),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            allOf(
              contains('500'),
              isNot(contains('at-1')),
              isNot(contains(_legacyEmail)),
            ),
          ),
        ),
      );
    });
  });

  group('interactive attempt fencing', () {
    test(
      'logout during sign-in stops it before anything is installed',
      () async {
        final world = _World();
        _seedLegacy(world);
        final service = world.service();
        await service.initialize();
        final started = Completer<void>();
        final hold = Completer<void>();
        world.legacyIdentityStarted = started;
        world.legacyIdentityHold = hold;

        final pending = service.signInWithDecent();
        await started.future;

        await service.logout();
        hold.complete();

        expect(await pending, DecentSignInOutcome.cancelled);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );
        expect(
          world.provider.snapshot.state,
          DecentOAuthSessionState.signedOut,
        );
        expect(await service.hasLinkedAccount(), isFalse);
      },
    );

    test('a cancel during sign-in keeps the usable legacy session', () async {
      final world = _World();
      _seedLegacy(world);
      final service = world.service();
      await service.initialize();
      final started = Completer<void>();
      final hold = Completer<void>();
      world.legacyIdentityStarted = started;
      world.legacyIdentityHold = hold;

      final pending = service.signInWithDecent();
      await started.future;

      service.cancelDecentSignIn();
      hold.complete();

      expect(await pending, DecentSignInOutcome.cancelled);
      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
      expect(world.store.values['password'], _legacyPassword);
      expect(await service.hasLinkedAccount(), isTrue);
    });
  });

  group('migration durability', () {
    test(
      'a cancel during the durable install keeps the legacy session usable',
      () async {
        final world = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: _uninstalledRecord(),
          },
        );
        _seedLegacy(world);
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        final service = world.service();
        await service.initialize();
        final gate = Completer<void>();
        world.store.writeGate = gate;
        world.store.gatedWriteKey = kDecentOAuthSessionStoreKey;
        world.store.writeStarted = Completer<void>();

        final pending = service.signInWithDecent();
        await world.store.writeStarted!.future;

        service.cancelDecentSignIn();
        gate.complete();

        expect(await pending, DecentSignInOutcome.cancelled);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          _noInstalledSession,
        );
        expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(world.store.values['oauth_registered_machines'], isNull);
        expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
        expect(
          await service.legacySignInAvailability(),
          DecentLegacySignInAvailability.available,
        );
        expect(await service.hasLinkedAccount(), isTrue);
        await service.fetchSerialNumbers();
        expect(
          world.apiRequests().last.headers['authorization'],
          startsWith('Basic '),
        );
      },
    );

    test('logout during the durable install invalidates the session', () async {
      final world = _World(
        stored: <String, String>{
          kDecentOAuthSessionStoreKey: _uninstalledRecord(),
        },
      );
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();
      final gate = Completer<void>();
      world.store.writeGate = gate;
      world.store.gatedWriteKey = kDecentOAuthSessionStoreKey;
      world.store.writeStarted = Completer<void>();

      final pending = service.signInWithDecent();
      await world.store.writeStarted!.future;

      final loggingOut = service.logout();
      expect(
        world.provider.snapshot.state,
        DecentOAuthSessionState.signedOut,
        reason: 'logout must fence the provider before an install is published',
      );
      gate.complete();

      expect(await pending, DecentSignInOutcome.cancelled);
      await loggingOut;
      expect(world.store.values['email'], isNull);
      expect(world.store.values['password'], isNull);
      expect(await service.hasLinkedAccount(), isFalse);

      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();
      expect(await restartedService.hasLinkedAccount(), isFalse);
      await expectLater(
        restartedService.fetchSerialNumbers(),
        throwsStateError,
      );

      final gateOff = world.fork();
      final gateOffService = DecentAccountService(
        httpClient: gateOff.httpClient,
        credentialStore: gateOff.store,
        baseUrl: _base,
      );
      await gateOffService.initialize();
      expect(
        await gateOffService.legacySignInAvailability(),
        isNot(DecentLegacySignInAvailability.available),
        reason: 'a sign-out during the install must not release the guard',
      );
      expect(await gateOffService.hasLinkedAccount(), isFalse);
      expect(gateOff.requests, isEmpty);
    });

    test(
      'an old attempt never releases the guard a newer attempt needs',
      () async {
        final world = _World();
        _seedLegacy(world);
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        world.snStatus = 500;
        final service = world.service();
        await service.initialize();
        final guardGate = Completer<void>();
        final guardStarted = Completer<void>();
        world.store.writeGate = guardGate;
        world.store.gatedWriteKey = kDecentLegacyRetiredStoreKey;
        world.store.writeStarted = guardStarted;

        final stale = service.signInWithDecent();
        await guardStarted.future;

        final installGate = Completer<void>();
        final installStarted = Completer<void>();
        world.store.writeGate = installGate;
        world.store.gatedWriteKey = kDecentOAuthSessionStoreKey;
        world.store.writeStarted = installStarted;

        final current = service.signInWithDecent();
        await pumpEventQueue();
        guardGate.complete();
        await installStarted.future;
        await pumpEventQueue();
        installGate.complete();

        expect(await stale, DecentSignInOutcome.cancelled);
        expect(await current, DecentSignInOutcome.migratedLegacyAccount);
        expect(
          world.store.operations
              .take(
                world.store.operations.indexOf(
                  'delete:$kDecentLegacyRetiredStoreKey',
                ),
              )
              .where(
                (operation) =>
                    operation == 'write:$kDecentOAuthMachinesStoreKey',
              ),
          hasLength(1),
          reason:
              'the stale attempt must finish releasing the guard before the '
              'newer attempt stages or commits anything',
        );
        expect(
          world.store.values[kDecentOAuthMachinesStoreKey],
          contains('1337'),
          reason: 'a superseded attempt never discards newer staged state',
        );
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('"accountId":"acct-1"'),
        );
        expect(
          world.store.values[kDecentLegacyRetiredStoreKey],
          isNot(kDecentLegacyRetirementPendingRecord),
        );
        expect(world.store.values['email'], isNull);
        expect(world.store.values['password'], isNull);
        expect(world.provider.snapshot.state, DecentOAuthSessionState.active);
        expect(await service.hasLinkedAccount(), isTrue);
      },
    );
  });

  group('legacy account seam', () {
    _MemoryStore legacyStore() => _MemoryStore(<String, String>{
      'email': _legacyEmail,
      'password': _legacyPassword,
    });

    test('a 401 through the seam invalidates the current credential', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/support/api/sn') {
          return http.Response('', 401);
        }
        return http.Response('ok', 200);
      });
      final service = DecentAccountService(
        httpClient: client,
        credentialStore: legacyStore(),
        baseUrl: _base,
      );

      final response = await service.sendAccountRequest(
        () => http.Request('GET', _snUri),
      );

      expect(response.statusCode, 401);
      expect(await service.isAuthKnownInvalid(), isTrue);
    });

    test('a stale 401 never invalidates a newer credential', () async {
      final held = Completer<void>();
      var snCalls = 0;
      final client = MockClient((request) async {
        if (request.url.path == '/support/api/sn') {
          snCalls++;
          if (snCalls == 1) {
            await held.future;
            return http.Response('', 401);
          }
          return http.Response('6272 DE-DE1PRO', 200);
        }
        if (request.url.path == '/support/api/login_test') {
          return http.Response('replacement-token', 200);
        }
        return http.Response('ok', 200);
      });
      final service = DecentAccountService(
        httpClient: client,
        credentialStore: legacyStore(),
        baseUrl: _base,
      );

      final pending = service.sendAccountRequest(
        () => http.Request('GET', _snUri),
      );
      await pumpEventQueue();
      expect(await service.login(_legacyEmail, 'password-2'), isTrue);
      held.complete();

      expect((await pending).statusCode, 401);
      expect(await service.isAuthKnownInvalid(), isFalse);
    });

    test('the seam refuses a cross-origin credential target', () async {
      final client = MockClient((request) async => http.Response('ok', 200));
      final service = DecentAccountService(
        httpClient: client,
        credentialStore: legacyStore(),
        baseUrl: _base,
      );

      await expectLater(
        service.sendAccountRequest(
          () => http.Request(
            'GET',
            Uri.parse('https://evil.example/support/api/sn'),
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('account request seam', () {
    test('sends an allowlisted read with Bearer and no redirects', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();

      final response = await service.sendAccountRequest(
        () => http.Request('GET', _snUri),
        replaySafe: true,
      );

      expect(response.statusCode, 200);
      final request = world.apiRequests().last;
      expect(request.headers['authorization'], 'Bearer at-1');
      expect(request.followRedirects, isFalse);
    });

    test('refuses an unsafe replay and a stale permission', () async {
      final world = _World();
      final service = world.service();
      await service.initialize();
      await service.signInWithDecent();
      final before = world.apiRequests().length;

      await expectLater(
        service.sendAccountRequest(
          () => http.Request('POST', Uri.parse('$_api/email?subject=a')),
          replaySafe: true,
        ),
        throwsArgumentError,
      );
      await expectLater(
        service.sendAccountRequest(
          () => http.Request('GET', _snUri),
          stillAllowed: () => false,
        ),
        throwsA(anything),
      );
      await expectLater(
        service.sendAccountRequest(
          () => http.Request(
            'GET',
            Uri.parse('https://example.com/support/api/sn'),
          ),
          replaySafe: true,
        ),
        throwsArgumentError,
      );
      expect(world.apiRequests(), hasLength(before));
    });

    test('keeps the legacy Basic path for the same seam', () async {
      final world = _World();
      _seedLegacy(world);
      final service = world.service();
      await service.initialize();
      await service.accountReady;

      final response = await service.sendAccountRequest(
        () => http.Request('GET', _snUri),
      );

      expect(response.statusCode, 200);
      final request = world.apiRequests().last;
      expect(request.headers['authorization'], startsWith('Basic '));
      expect(request.followRedirects, isFalse);
    });

    test(
      'refuses every request when the legacy credential was retired',
      () async {
        final world = _World(
          stored: <String, String>{
            kDecentLegacyRetiredStoreKey: 'acct-1',
            'email': _legacyEmail,
            'password': _legacyPassword,
          },
        );
        final service = world.service();
        await service.initialize();

        await expectLater(service.fetchSerialNumbers(), throwsStateError);
        await expectLater(
          service.sendAccountRequest(() => http.Request('GET', _snUri)),
          throwsStateError,
        );
        expect(world.apiRequests(), isEmpty);
      },
    );
  });

  group('legacy retirement with the OAuth gate off', () {
    Map<String, String> retiredStore() => <String, String>{
      kDecentLegacyRetiredStoreKey: '1',
      'email': _legacyEmail,
      'password': _legacyPassword,
      'registered_machines': jsonEncode(<String, Object?>{
        'account': _legacyEmail,
        'machines': <Map<String, dynamic>>[_singleMachine()],
      }),
    };

    test(
      'a surviving legacy credential stays unusable at every entry point',
      () async {
        final world = _World(stored: retiredStore());
        world.store.failingDeleteKeys.addAll(<String>['email', 'password']);
        final service = DecentAccountService(
          httpClient: world.httpClient,
          credentialStore: world.store,
          baseUrl: _base,
        );
        await service.initialize();

        expect(service.oauthEnabled, isFalse);
        expect(
          await service.legacySignInAvailability(),
          DecentLegacySignInAvailability.retired,
        );
        expect(await service.hasLinkedAccount(), isFalse);
        expect(await service.isLoggedIn(), isFalse);
        expect(await service.getEmail(), isNull);
        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.unauthenticated,
        );
        expect(service.legacyCleanupPending, isTrue);
        expect(service.usableRegisteredMachines, isEmpty);

        await expectLater(service.fetchSerialNumbers(), throwsStateError);
        await expectLater(
          service.sendAccountRequest(() => http.Request('GET', _snUri)),
          throwsStateError,
        );
        await expectLater(
          service.sendSupportMessage(subject: 'subject', body: 'body'),
          throwsStateError,
        );
        await expectLater(
          service.uploadAppLogs(
            '{}',
            isAllowed: () => true,
            timeout: const Duration(seconds: 1),
          ),
          throwsStateError,
        );
        await expectLater(
          service.login(_legacyEmail, _legacyPassword),
          throwsStateError,
        );
        expect(world.requests, isEmpty);
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
      },
    );

    test('a later start independently removes the surviving keys', () async {
      final world = _World(stored: retiredStore());
      world.store.failingDeleteKeys.add('password');
      final service = DecentAccountService(
        httpClient: world.httpClient,
        credentialStore: world.store,
        baseUrl: _base,
      );
      await service.initialize();

      expect(world.store.values['email'], isNull);
      expect(world.store.values['registered_machines'], isNull);
      expect(world.store.values['password'], _legacyPassword);
      expect(await service.hasLinkedAccount(), isFalse);
      expect(service.legacyCleanupPending, isTrue);

      final repaired = world.fork();
      final repairedService = DecentAccountService(
        httpClient: repaired.httpClient,
        credentialStore: repaired.store,
        baseUrl: _base,
      );
      await repairedService.initialize();

      expect(repaired.store.values['password'], isNull);
      expect(repaired.store.values[kDecentLegacyRetiredStoreKey], isNotNull);
      expect(await repairedService.hasLinkedAccount(), isFalse);
      expect(repairedService.legacyCleanupPending, isFalse);
      await expectLater(repairedService.fetchSerialNumbers(), throwsStateError);
      expect(repaired.requests, isEmpty);
    });

    test(
      'an unreadable retirement marker fails closed and destroys nothing',
      () async {
        final world = _World(stored: retiredStore());
        world.store.failingReadKey = kDecentLegacyRetiredStoreKey;
        final service = DecentAccountService(
          httpClient: world.httpClient,
          credentialStore: world.store,
          baseUrl: _base,
        );
        await service.initialize();

        await expectLater(service.hasLinkedAccount(), throwsStateError);
        expect(await service.isLoggedIn(), isFalse);
        expect(await service.getEmail(), isNull);
        expect(
          await service.legacySignInAvailability(),
          DecentLegacySignInAvailability.unverified,
        );
        expect(service.legacyCleanupPending, isFalse);
        expect(
          await service.verifyStoredCredentialsStatus(),
          DecentAccountStatus.indeterminate,
        );
        expect(await service.legacyAccountMigratable(), isFalse);
        await expectLater(service.fetchSerialNumbers(), throwsStateError);
        await expectLater(
          service.login(_legacyEmail, _legacyPassword),
          throwsStateError,
        );
        expect(world.requests, isEmpty);
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(world.store.values['registered_machines'], isNotNull);
      },
    );

    test('a transient unreadable marker is probed again before anything is '
        'admitted', () async {
      final world = _World();
      _seedLegacy(world);
      world.store.retirementReadFaults = 1;
      final service = DecentAccountService(
        httpClient: world.httpClient,
        credentialStore: world.store,
        baseUrl: _base,
      );

      expect(
        await service.verifyStoredCredentialsStatus(),
        DecentAccountStatus.indeterminate,
      );
      expect(world.requests, isEmpty);
      expect(
        world.store.reads.where((key) => key == kDecentLegacyRetiredStoreKey),
        hasLength(1),
      );

      expect(
        await service.verifyStoredCredentialsStatus(),
        DecentAccountStatus.authenticated,
      );
      expect(
        world.store.reads.where((key) => key == kDecentLegacyRetiredStoreKey),
        hasLength(2),
      );
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
    });

    test('an absent marker keeps the legacy credential usable', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = DecentAccountService(
        httpClient: world.httpClient,
        credentialStore: world.store,
        baseUrl: _base,
      );
      await service.initialize();

      expect(await service.hasLinkedAccount(), isTrue);
      expect(await service.isLoggedIn(), isTrue);
      expect(await service.getEmail(), _legacyEmail);
      expect(
        await service.legacySignInAvailability(),
        DecentLegacySignInAvailability.available,
      );
      expect(service.legacyCleanupPending, isFalse);
      expect(await service.fetchSerialNumbers(), <String>['1337']);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
      expect(await service.login(_legacyEmail, 'replacement'), isTrue);
    });

    test('logout keeps the marker that blocks a surviving key', () async {
      final world = _World(stored: retiredStore());
      world.store.failingDeleteKeys.addAll(<String>['email', 'password']);
      final service = DecentAccountService(
        httpClient: world.httpClient,
        credentialStore: world.store,
        baseUrl: _base,
      );
      await service.initialize();

      await expectLater(service.logout(), throwsStateError);

      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNotNull);
      final restarted = world.fork();
      final restartedService = DecentAccountService(
        httpClient: restarted.httpClient,
        credentialStore: restarted.store,
        baseUrl: _base,
      );
      await restartedService.initialize();

      expect(await restartedService.hasLinkedAccount(), isFalse);
      await expectLater(
        restartedService.fetchSerialNumbers(),
        throwsStateError,
      );
      expect(restarted.requests, isEmpty);
    });

    test(
      'the retirement marker is resolved before any credential is sent',
      () async {
        final world = _World(stored: retiredStore());
        world.store.gatedReadKey = kDecentLegacyRetiredStoreKey;
        world.store.readGate = Completer<void>();
        world.store.readStarted = Completer<void>();
        final service = DecentAccountService(
          httpClient: world.httpClient,
          credentialStore: world.store,
          baseUrl: _base,
        );

        final pending = service.isLoggedIn();
        await world.store.readStarted!.future;
        expect(world.requests, isEmpty);

        world.store.readGate!.complete();

        expect(await pending, isFalse);
        expect(world.requests, isEmpty);
      },
    );
  });

  group('legacy cleanup after an OAuth install', () {
    test('a surviving credential is reported, blocked and retried', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();
      world.store.failingDeleteKeys.addAll(<String>['email', 'password']);

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.signedInWithPendingLegacyCleanup);
      expect(service.legacyCleanupPending, isTrue);
      expect(world.store.values[kDecentOAuthSessionStoreKey], contains('at-1'));
      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNotNull);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(world.store.values['registered_machines'], isNull);
      expect(await service.hasLinkedAccount(), isTrue);

      await service.fetchSerialNumbers();
      final sn = world
          .apiRequests()
          .where((request) => request.url.path == '/support/api/sn')
          .toList();
      expect(sn, isNotEmpty);
      expect(sn.last.headers['authorization'], 'Bearer at-1');

      final gateOff = world.fork();
      final gateOffService = DecentAccountService(
        httpClient: gateOff.httpClient,
        credentialStore: gateOff.store,
        baseUrl: _base,
      );
      await gateOffService.initialize();

      expect(await gateOffService.hasLinkedAccount(), isFalse);
      await expectLater(gateOffService.fetchSerialNumbers(), throwsStateError);
      expect(gateOff.requests, isEmpty);

      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();

      expect(restarted.store.values['email'], isNull);
      expect(restarted.store.values['password'], isNull);
      expect(restartedService.legacyCleanupPending, isFalse);
      expect(await restartedService.hasLinkedAccount(), isTrue);
      expect(await restartedService.fetchSerialNumbers(), <String>['1337']);
    });

    test(
      'a marker write that fails rejects before the install keeps the legacy '
      'credential',
      () async {
        final world = _World();
        _seedLegacy(world);
        _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
        final service = world.service();
        await service.initialize();
        world.store.failingWriteKey = kDecentLegacyRetiredStoreKey;
        world.store.failingDeleteKeys.addAll(<String>['email', 'password']);

        await expectLater(
          service.signInWithDecent(),
          _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          _noInstalledSession,
        );
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(world.store.values['registered_machines'], isNotNull);
        expect(world.store.values[kDecentOAuthMachinesStoreKey], isNull);
        expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(service.legacyCleanupPending, isFalse);
        expect(await service.hasLinkedAccount(), isTrue);
        await service.fetchSerialNumbers();
        expect(
          world.apiRequests().last.headers['authorization'],
          startsWith('Basic '),
        );

        final restarted = world.fork();
        final restartedService = restarted.service();
        await restartedService.initialize();

        expect(await restartedService.hasLinkedAccount(), isTrue);
        expect(
          await restartedService.legacySignInAvailability(),
          DecentLegacySignInAvailability.available,
        );

        final restartedGateOff = world.fork();
        final restartedGateOffService = _gateOffFor(restartedGateOff);
        await restartedGateOffService.initialize();

        expect(await restartedGateOffService.hasLinkedAccount(), isTrue);
        await restartedGateOffService.fetchSerialNumbers();
        expect(
          restartedGateOff.apiRequests().last.headers['authorization'],
          startsWith('Basic '),
        );
      },
    );
  });

  group('pending retirement guard', () {
    Map<String, String> pendingStore({bool uninstalled = false}) =>
        <String, String>{
          kDecentLegacyRetiredStoreKey: kDecentLegacyRetirementPendingRecord,
          'email': _legacyEmail,
          'password': _legacyPassword,
          'registered_machines': jsonEncode(<String, Object?>{
            'account': _legacyEmail,
            'machines': <Map<String, String>>[_singleMachine()],
          }),
          if (uninstalled) kDecentOAuthSessionStoreKey: _uninstalledRecord(),
        };

    Map<String, String> uninstalledLegacyStore() => <String, String>{
      kDecentOAuthSessionStoreKey: _uninstalledRecord(),
      'email': _legacyEmail,
      'password': _legacyPassword,
      'registered_machines': jsonEncode(<String, Object?>{
        'account': _legacyEmail,
        'machines': <Map<String, String>>[_singleMachine()],
      }),
    };

    test('an unproven rollback keeps the guard and refuses the legacy '
        'credential', () async {
      final world = _World(stored: uninstalledLegacyStore());
      final service = world.service();
      await service.initialize();
      expect(world.provider.snapshot.provesUncommittedInstall, isTrue);
      world.store.sessionReadBackFaults = 1;
      world.store.stateWriteFailureQueue['neverInstalled'] = <Object>[
        StateError('keystore unavailable'),
      ];

      await expectLater(
        service.signInWithDecent(),
        _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(
        world.store.values[kDecentLegacyRetiredStoreKey],
        kDecentLegacyRetirementPendingRecord,
      );
      expect(world.provider.snapshot.provesUncommittedInstall, isFalse);
      expect(
        world.provider.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );
      expect(
        world.provider.snapshot.reauthenticationReason,
        DecentOAuthReauthenticationReason.unreadable,
      );
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(service.legacyCleanupPending, isFalse);
      expect(await service.hasLinkedAccount(), isFalse);
      expect(await service.isLoggedIn(), isFalse);
      expect(
        await service.legacySignInAvailability(),
        DecentLegacySignInAvailability.retired,
      );
      final before = world.apiRequests().length;
      await expectLater(
        service.fetchSerialNumbers(),
        _throwsOAuthSession(
          DecentOAuthSessionErrorKind.reauthenticationRequired,
        ),
      );
      await expectLater(
        service.login(_legacyEmail, _legacyPassword),
        throwsStateError,
      );
      expect(world.apiRequests(), hasLength(before));

      final gateOff = world.fork();
      final gateOffService = _gateOffFor(gateOff);
      await gateOffService.initialize();

      expect(
        gateOff.store.values[kDecentLegacyRetiredStoreKey],
        kDecentLegacyRetirementPendingRecord,
      );
      expect(await gateOffService.hasLinkedAccount(), isFalse);
      expect(
        await gateOffService.legacySignInAvailability(),
        DecentLegacySignInAvailability.retired,
      );
      await expectLater(gateOffService.fetchSerialNumbers(), throwsStateError);
      await expectLater(
        gateOffService.login(_legacyEmail, _legacyPassword),
        throwsStateError,
      );
      expect(gateOff.apiRequests(), isEmpty);
      expect(
        gateOff.store.reads,
        isNot(contains(kDecentOAuthSessionStoreKey)),
        reason: 'a gate-off start reads no OAuth storage',
      );
    });

    test(
      'a confirmed rollback releases the guard and keeps the legacy link',
      () async {
        final world = _World(stored: uninstalledLegacyStore());
        final service = world.service();
        await service.initialize();
        world.store.sessionReadBackFaults = 1;
        world.store.stagedDeleteAppliedThenFailed = true;

        await expectLater(
          service.signInWithDecent(),
          _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
        expect(world.provider.snapshot.provesUncommittedInstall, isTrue);
        expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          _noInstalledSession,
        );
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        expect(await service.hasLinkedAccount(), isTrue);
        expect(
          await service.legacySignInAvailability(),
          DecentLegacySignInAvailability.available,
        );
        await service.fetchSerialNumbers();
        expect(
          world.apiRequests().last.headers['authorization'],
          startsWith('Basic '),
        );
      },
    );

    test('a guard that is not read back rejects the install and fails '
        'closed', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();
      world.store.corruptRetirementReadBack = true;

      await expectLater(
        service.signInWithDecent(),
        _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        _noInstalledSession,
      );
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
      expect(await service.hasLinkedAccount(), isFalse);
      final before = world.apiRequests().length;
      await expectLater(service.fetchSerialNumbers(), throwsStateError);
      expect(world.apiRequests(), hasLength(before));
    });

    test('a guard whose write is not acknowledged is acknowledged again on '
        'the next attempt', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();
      world.store.failRetirementWriteAck = true;

      await expectLater(
        service.signInWithDecent(),
        _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
      );
      expect(
        world.store.values[kDecentLegacyRetiredStoreKey],
        kDecentLegacyRetirementPendingRecord,
      );
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        _noInstalledSession,
      );

      await expectLater(
        service.signInWithDecent(),
        _throwsOAuthSession(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        _noInstalledSession,
      );
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
      expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
      expect(await service.hasLinkedAccount(), isFalse);
      expect(await service.isLoggedIn(), isFalse);
      expect(
        await service.legacySignInAvailability(),
        DecentLegacySignInAvailability.retired,
      );
      final dispatched = world.apiRequests().length;
      await expectLater(service.fetchSerialNumbers(), throwsStateError);
      expect(world.apiRequests(), hasLength(dispatched));

      world.store.failRetirementWriteAck = false;
      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();

      expect(restarted.store.values[kDecentLegacyRetiredStoreKey], isNull);
      expect(await restartedService.legacyAccountMigratable(), isTrue);
      expect(await restartedService.hasLinkedAccount(), isTrue);
    });

    test('a promotion that failed keeps a gate-off start off Basic', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();
      world.store.failRetirementPromotion = true;
      world.store.failingDeleteKeys.addAll(<String>['email', 'password']);

      final outcome = await service.signInWithDecent();

      expect(outcome, DecentSignInOutcome.signedInWithPendingLegacyCleanup);
      expect(service.legacyCleanupPending, isTrue);
      expect(world.store.values[kDecentOAuthSessionStoreKey], contains('at-1'));
      expect(
        world.store.values[kDecentLegacyRetiredStoreKey],
        kDecentLegacyRetirementPendingRecord,
      );
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(await service.hasLinkedAccount(), isTrue);

      final gateOff = world.fork();
      final gateOffService = _gateOffFor(gateOff);
      await gateOffService.initialize();

      expect(await gateOffService.hasLinkedAccount(), isFalse);
      expect(await gateOffService.isLoggedIn(), isFalse);
      expect(await gateOffService.getEmail(), isNull);
      expect(
        await gateOffService.legacySignInAvailability(),
        DecentLegacySignInAvailability.retired,
      );
      await expectLater(gateOffService.fetchSerialNumbers(), throwsStateError);
      await expectLater(
        gateOffService.login(_legacyEmail, _legacyPassword),
        throwsStateError,
      );
      expect(gateOff.store.values['email'], _legacyEmail);
      expect(gateOff.store.values['password'], _legacyPassword);
      expect(
        gateOff.store.values[kDecentLegacyRetiredStoreKey],
        kDecentLegacyRetirementPendingRecord,
      );
      expect(
        gateOff.store.reads,
        isNot(contains(kDecentOAuthSessionStoreKey)),
        reason: 'a gate-off start reads no OAuth storage',
      );
      expect(gateOff.requests, isEmpty);
    });

    test('an affirmatively uninstalled guard is released and the legacy link '
        'returns', () async {
      final world = _World(stored: pendingStore(uninstalled: true));
      final service = world.service();
      await service.initialize();

      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNull);
      expect(world.provider.snapshot.state, DecentOAuthSessionState.absent);
      expect(
        await service.legacySignInAvailability(),
        DecentLegacySignInAvailability.available,
      );
      expect(await service.hasLinkedAccount(), isTrue);
      expect(await service.legacyAccountMigratable(), isTrue);
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        _noInstalledSession,
      );
      expect(await service.fetchSerialNumbers(), <String>['1337']);
      expect(
        world.apiRequests().last.headers['authorization'],
        startsWith('Basic '),
      );
    });

    test(
      'an ambiguous absence keeps the guard and refuses the legacy credential',
      () async {
        final world = _World(stored: pendingStore());
        final service = world.service();
        await service.initialize();

        expect(
          world.store.values[kDecentLegacyRetiredStoreKey],
          kDecentLegacyRetirementPendingRecord,
        );
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(await service.hasLinkedAccount(), isFalse);
        expect(await service.isLoggedIn(), isFalse);
        expect(await service.legacyAccountMigratable(), isFalse);
        expect(
          await service.legacySignInAvailability(),
          DecentLegacySignInAvailability.retired,
        );
        await expectLater(service.fetchSerialNumbers(), throwsA(anything));
        await expectLater(
          service.login(_legacyEmail, _legacyPassword),
          throwsA(anything),
        );
        expect(world.apiRequests(), isEmpty);
      },
    );

    test('a committed session that a later logout removed cannot release the '
        'guard for a surviving credential', () async {
      final world = _World();
      _seedLegacy(world);
      _seedLegacyMachines(world, <Map<String, dynamic>>[_singleMachine()]);
      final service = world.service();
      await service.initialize();
      world.store.failRetirementPromotion = true;
      world.store.failingDeleteKeys.addAll(<String>['email', 'password']);

      expect(
        await service.signInWithDecent(),
        DecentSignInOutcome.signedInWithPendingLegacyCleanup,
      );
      expect(
        world.store.values[kDecentLegacyRetiredStoreKey],
        kDecentLegacyRetirementPendingRecord,
      );
      expect(world.store.values[kDecentOAuthSessionStoreKey], contains('at-1'));

      world.store.failingWriteKey = kDecentOAuthSessionStoreKey;
      await expectLater(service.logout(), throwsA(anything));
      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(world.store.values['password'], _legacyPassword);

      world.store.failingWriteKey = null;
      final restarted = world.fork();
      final restartedService = restarted.service();
      await restartedService.initialize();

      expect(
        restarted.store.values[kDecentLegacyRetiredStoreKey],
        '1',
        reason:
            'the start now reads the signed-out fallback record as a committed '
            'install, so it promotes the guard instead of leaving it pending; '
            'promotion still refuses Basic and completes the cleanup',
      );
      expect(restarted.store.values['password'], isNull);
      expect(await restartedService.hasLinkedAccount(), isFalse);
      expect(await restartedService.isLoggedIn(), isFalse);
      expect(
        await restartedService.legacySignInAvailability(),
        DecentLegacySignInAvailability.retired,
      );
      await expectLater(
        restartedService.fetchSerialNumbers(),
        throwsA(anything),
      );
      expect(restarted.apiRequests(), isEmpty);
    });

    test('a committed session promotes the guard and cleans up', () async {
      final world = _World(
        stored: <String, String>{
          ...pendingStore(),
          kDecentOAuthSessionStoreKey: jsonEncode(<String, Object?>{
            'v': 1,
            'state': 'reauthenticationRequired',
            'reason': 'rejected',
            'accountId': 'acct-1',
          }),
        },
      );
      final service = world.service();
      await service.initialize();

      expect(
        world.store.values[kDecentLegacyRetiredStoreKey],
        isNot(kDecentLegacyRetirementPendingRecord),
      );
      expect(world.store.values[kDecentLegacyRetiredStoreKey], isNotNull);
      expect(world.store.values['email'], isNull);
      expect(world.store.values['password'], isNull);
      expect(world.store.values['registered_machines'], isNull);
      expect(service.legacyCleanupPending, isFalse);
      expect(await service.hasLinkedAccount(), isFalse);
      expect(world.apiRequests(), isEmpty);
    });

    test(
      'an unreadable session keeps the guard and destroys nothing',
      () async {
        final world = _World(stored: pendingStore());
        world.store.failingReadKey = kDecentOAuthSessionStoreKey;
        final service = world.service();
        await service.initialize();

        expect(
          world.store.values[kDecentLegacyRetiredStoreKey],
          kDecentLegacyRetirementPendingRecord,
        );
        expect(world.store.values['email'], _legacyEmail);
        expect(world.store.values['password'], _legacyPassword);
        expect(service.legacyCleanupPending, isFalse);
        expect(await service.hasLinkedAccount(), isFalse);
        expect(await service.isLoggedIn(), isFalse);
        expect(
          await service.legacySignInAvailability(),
          DecentLegacySignInAvailability.retired,
        );
        await expectLater(service.fetchSerialNumbers(), throwsA(anything));
        expect(world.requests, isEmpty);
      },
    );

    test('a guard that cannot be released refuses Basic', () async {
      final world = _World(stored: pendingStore(uninstalled: true));
      world.store.failingDeleteKey = kDecentLegacyRetiredStoreKey;
      final service = world.service();
      await service.initialize();

      expect(
        world.store.values[kDecentLegacyRetiredStoreKey],
        kDecentLegacyRetirementPendingRecord,
      );
      expect(await service.hasLinkedAccount(), isFalse);
      expect(
        await service.legacySignInAvailability(),
        DecentLegacySignInAvailability.retired,
      );
      expect(world.store.values['email'], _legacyEmail);
      expect(world.store.values['password'], _legacyPassword);
      await expectLater(
        service.sendAccountRequest(() => http.Request('GET', _snUri)),
        throwsStateError,
      );
      expect(world.apiRequests(), isEmpty);
    });
  });
}
