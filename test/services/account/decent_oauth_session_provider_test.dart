import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/account/credential_store.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';

const String kTokenUrl = 'https://decentespresso.com/support/oauth2/token';
const String kLogoutUrl = 'https://decentespresso.com/support/api/logout';
const String kApiBase = 'https://decentespresso.com/support/api';

final Uri kAccountRequest = Uri.parse('$kApiBase/account');
final Uri kRedirect = Uri.parse('http://127.0.0.1:8721/callback');

http.Response tokenResponse(int generation) => http.Response(
  jsonEncode(<String, Object?>{
    'access_token': 'at-$generation',
    'refresh_token': 'rt-$generation',
    'expires_in': 3600,
  }),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

DecentOAuthSession session({
  String accessToken = 'at-1',
  String refreshToken = 'rt-1',
  String accountId = 'acct-1',
  String? email = 'owner@example.com',
  Duration lifetime = const Duration(hours: 1),
}) => DecentOAuthSession(
  tokens: OAuthTokenPair(
    accessToken: accessToken,
    refreshToken: refreshToken,
    expiresAt: clock.now().add(lifetime),
  ),
  identity: DecentAccountIdentity(accountId: accountId, email: email),
);

class _Store implements CredentialStore {
  _Store([Map<String, String>? values]) : values = <String, String>{...?values};

  final Map<String, String> values;
  Object? readError;
  Object? writeError;
  Object? deleteError;
  Object? stagedDeleteError;
  bool stagedDeleteAppliedThenFailed = false;
  bool ignoreSessionDelete = false;
  bool corruptReadBack = false;
  int sessionReadBackFaults = 0;
  bool sessionReadBackThrows = false;
  bool _sessionReadBackFault = false;
  Completer<void>? writeGate;
  final Map<String, Completer<void>> stateWriteGates =
      <String, Completer<void>>{};
  final Map<String, Object> stateWriteFailures = <String, Object>{};
  final Map<String, List<Object>> stateWriteFailureQueue =
      <String, List<Object>>{};

  /// Successive writes of one envelope state consume these steps first:
  /// `after` applies the write and then fails its read-back, `before` throws
  /// without applying.
  final Map<String, List<String>> stateWriteSteps = <String, List<String>>{};
  int writes = 0;

  /// Reads and deletes of one key can be held so a test can withdraw the
  /// caller guard or supersede the generation while the provider awaits them.
  final List<String> readKeys = <String>[];
  final Map<String, Completer<void>> readGates = <String, Completer<void>>{};
  final Map<String, Completer<void>> readStarted = <String, Completer<void>>{};
  final Map<String, Completer<void>> deleteGates = <String, Completer<void>>{};
  final Map<String, Completer<void>> deleteStarted =
      <String, Completer<void>>{};

  /// Deletes of these keys apply and then report a failure.
  final Set<String> deleteAppliedThenFailed = <String>{};

  /// Deletes of these keys are refused before anything is removed.
  final Map<String, Object> deleteFailures = <String, Object>{};

  @override
  Future<String?> read({required String key}) async {
    readKeys.add(key);
    final failure = readError;
    if (failure != null) throw failure;
    final gate = readGates[key];
    if (gate != null) {
      final started = readStarted[key];
      if (started != null && !started.isCompleted) started.complete();
      await gate.future;
    }
    final value = values[key];
    if (key == kDecentOAuthSessionStoreKey) {
      if (_sessionReadBackFault) {
        _sessionReadBackFault = false;
        if (sessionReadBackThrows) throw StateError('read-back failed');
        return '${value ?? ''}#';
      }
      if (corruptReadBack) return '${value ?? ''}#';
    }
    return value;
  }

  @override
  Future<void> write({required String key, required String value}) async {
    final state = key == kDecentOAuthSessionStoreKey ? _stateOf(value) : null;
    var failsReadBack = false;
    final steps = state == null ? null : stateWriteSteps[state];
    if (steps != null && steps.isNotEmpty) {
      final step = steps.removeAt(0);
      if (step == 'before') throw StateError('the $state write was refused');
      failsReadBack = step == 'after';
    }
    final gate = state == null ? null : stateWriteGates[state];
    if (gate != null) await gate.future;
    final hold = writeGate;
    if (hold != null) await hold.future;
    final queued = state == null ? null : stateWriteFailureQueue[state];
    final queuedFailure = queued == null || queued.isEmpty
        ? null
        : queued.removeAt(0);
    final failure =
        (state == null ? null : stateWriteFailures.remove(state)) ??
        queuedFailure ??
        writeError;
    if (failure != null) throw failure;
    values[key] = value;
    writes++;
    if (failsReadBack) _sessionReadBackFault = true;
    if (key == kDecentOAuthSessionStoreKey && sessionReadBackFaults > 0) {
      sessionReadBackFaults--;
      _sessionReadBackFault = true;
    }
  }

  @override
  Future<void> delete({required String key}) async {
    final gate = deleteGates[key];
    if (gate != null) {
      final started = deleteStarted[key];
      if (started != null && !started.isCompleted) started.complete();
      await gate.future;
    }
    final failure =
        deleteFailures[key] ??
        (key == kDecentOAuthSessionStagedStoreKey ? stagedDeleteError : null) ??
        deleteError;
    if (failure != null) throw failure;
    if (key == kDecentOAuthSessionStoreKey && ignoreSessionDelete) return;
    values.remove(key);
    if (deleteAppliedThenFailed.contains(key)) {
      throw StateError('the $key delete was not acknowledged');
    }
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

class _World {
  _World({
    Map<String, String>? stored,
    Map<String, String>? legacyStored,
    this.reachable,
  }) : store = _Store(stored),
       quarantine = _Store(legacyStored);

  final _Store store;

  /// The independent legacy store that holds the token-free quarantine marker.
  final _Store quarantine;
  final Future<bool> Function()? reachable;
  final List<http.Request> requests = <http.Request>[];
  Future<http.Response> Function(http.Request request)? handler;
  int tokenCalls = 0;
  DecentOAuthSessionProvider? _provider;

  DecentOAuthSessionProvider start({
    Duration leeway = const Duration(minutes: 1),
    Duration cooldown = const Duration(seconds: 30),
  }) {
    _provider?.dispose();
    return _provider = DecentOAuthSessionProvider(
      client: DecentOAuthClient(
        httpClient: MockClient(_handle),
        browserAdapter: _NoBrowser(),
        redirectUri: kRedirect,
      ),
      credentialStore: store,
      quarantine: quarantine,
      originReachable: reachable,
      refreshLeeway: leeway,
      unreachableCooldown: cooldown,
    );
  }

  List<http.Request> toApi() => requests.where((request) {
    final url = request.url.toString();
    return url.startsWith(kApiBase) && url != kLogoutUrl;
  }).toList();

  Future<http.Response> _handle(http.Request request) {
    requests.add(request);
    final url = request.url.toString();
    if (url == kTokenUrl) tokenCalls++;
    final custom = handler;
    if (custom != null) return custom(request);
    if (url == kTokenUrl) return Future.value(tokenResponse(tokenCalls + 1));
    if (url == kLogoutUrl) return Future.value(http.Response('', 204));
    return Future.value(http.Response('ok', 200));
  }
}

class _NoBrowser implements OAuthBrowserAdapter {
  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async => null;

  @override
  Future<void> close() async {}
}

Matcher throwsSessionError(DecentOAuthSessionErrorKind kind) => throwsA(
  isA<DecentOAuthSessionException>().having((e) => e.kind, 'kind', kind),
);

void main() {
  late DateTime current;
  late _World world;

  setUp(() {
    current = DateTime.utc(2026, 1, 1, 12);
    world = _World();
  });

  Future<T> run<T>(Future<T> Function() body) =>
      withClock(Clock(() => current), body);

  group('persistence', () {
    test(
      'installs, survives a restart and dispatches with the stored pair',
      () {
        return run(() async {
          final provider = world.start();
          expect(provider.snapshot.state, DecentOAuthSessionState.absent);
          expect(provider.snapshot.hasSession, isFalse);

          await provider.install(session());
          expect(provider.snapshot.state, DecentOAuthSessionState.active);
          expect(provider.snapshot.identity?.accountId, 'acct-1');

          final restarted = world.start();
          await restarted.load();
          expect(restarted.snapshot.state, DecentOAuthSessionState.active);
          expect(restarted.snapshot.hasSession, isTrue);
          expect(restarted.snapshot.identity?.accountId, 'acct-1');
          expect(restarted.snapshot.identity?.email, 'owner@example.com');

          final response = await restarted.send(
            () => http.Request('GET', kAccountRequest),
          );
          expect(response.statusCode, 200);
          expect(world.tokenCalls, 0);
          expect(world.toApi().single.headers['authorization'], 'Bearer at-1');
        });
      },
    );

    test('renews on demand inside the leeway without user interaction', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(minutes: 59, seconds: 30));

        final response = await provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        expect(response.statusCode, 200);
        expect(world.tokenCalls, 1);
        expect(world.toApi().single.headers['authorization'], 'Bearer at-2');
        expect(provider.snapshot.state, DecentOAuthSessionState.active);
        expect(provider.snapshot.identity?.accountId, 'acct-1');
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('at-2'),
        );
      });
    });

    test('a malformed, unknown or unreadable envelope fails closed', () {
      return run(() async {
        for (final stored in <String>[
          '{not json',
          jsonEncode(<String, Object?>{'v': 99, 'state': 'active'}),
          jsonEncode(<String, Object?>{'v': 1, 'state': 'active'}),
          jsonEncode(<String, Object?>{'v': 1, 'state': 'unexpected'}),
        ]) {
          final scoped = _World(
            stored: <String, String>{kDecentOAuthSessionStoreKey: stored},
          );
          final provider = scoped.start();
          await provider.load();
          expect(
            provider.snapshot.state,
            DecentOAuthSessionState.reauthenticationRequired,
            reason: stored,
          );
          expect(
            provider.snapshot.reauthenticationReason,
            DecentOAuthReauthenticationReason.unreadable,
          );
          await expectLater(
            provider.send(() => http.Request('GET', kAccountRequest)),
            throwsSessionError(
              DecentOAuthSessionErrorKind.reauthenticationRequired,
            ),
          );
          expect(scoped.requests, isEmpty);
        }

        world.store.readError = StateError('keychain locked');
        final provider = world.start();
        await provider.load();
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        expect(world.requests, isEmpty);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);

        world.store.readError = null;
        await provider.install(session());
        expect(provider.snapshot.state, DecentOAuthSessionState.active);
        final recovered = await provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        expect(recovered.statusCode, 200);
        expect(world.toApi().single.headers['authorization'], 'Bearer at-1');
      });
    });

    test('an install that cannot be read back is not published', () {
      return run(() async {
        final provider = world.start();
        world.store.corruptReadBack = true;

        await expectLater(
          provider.install(session()),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        expect(provider.snapshot.hasSession, isFalse);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(world.requests, isEmpty);
      });
    });

    test('account switch keeps only the newly installed identity', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        await provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
            email: 'other@example.com',
          ),
        );

        expect(provider.snapshot.identity?.accountId, 'acct-2');
        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.identity?.accountId, 'acct-2');
        expect(restarted.snapshot.identity?.email, 'other@example.com');
        await restarted.send(() => http.Request('GET', kAccountRequest));
        expect(world.toApi().single.headers['authorization'], 'Bearer at-9');
      });
    });
  });

  group('renewal', () {
    test(
      'an ambiguous dispatch requires reauthentication and never replays',
      () {
        return run(() async {
          final provider = world.start();
          await provider.install(session());
          current = current.add(const Duration(hours: 2));
          world.handler = (request) async => http.Response('{}', 500);

          await expectLater(
            provider.send(() => http.Request('GET', kAccountRequest)),
            throwsSessionError(
              DecentOAuthSessionErrorKind.reauthenticationRequired,
            ),
          );
          expect(
            provider.snapshot.state,
            DecentOAuthSessionState.reauthenticationRequired,
          );
          expect(
            provider.snapshot.reauthenticationReason,
            DecentOAuthReauthenticationReason.interrupted,
          );
          expect(world.tokenCalls, 1);
          expect(world.toApi(), isEmpty);

          final stored = world.store.values[kDecentOAuthSessionStoreKey]!;
          expect(stored, contains('interrupted'));
          expect(stored, isNot(contains('rt-1')));
          expect(stored, isNot(contains('at-1')));

          final restarted = world.start();
          await restarted.load();
          expect(
            restarted.snapshot.state,
            DecentOAuthSessionState.reauthenticationRequired,
          );
          expect(
            restarted.snapshot.reauthenticationReason,
            DecentOAuthReauthenticationReason.interrupted,
          );
          await expectLater(
            restarted.send(() => http.Request('GET', kAccountRequest)),
            throwsSessionError(
              DecentOAuthSessionErrorKind.reauthenticationRequired,
            ),
          );
          expect(world.tokenCalls, 1);
          expect(world.requests, hasLength(1));
        });
      },
    );

    test('a rejected refresh requires reauthentication and stops retrying', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));
        world.handler = (request) async =>
            http.Response('{"error":"invalid_grant"}', 400);

        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.rejected,
        );
        await pumpEventQueue();
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('"reason":"rejected"'),
        );

        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(world.tokenCalls, 1);
        expect(world.toApi(), isEmpty);
      });
    });

    test('a definite pre-dispatch outage keeps the session recoverable', () {
      var probes = 0;
      var reachable = false;
      world = _World(
        reachable: () async {
          probes++;
          return reachable;
        },
      );
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));

        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.renewalUnavailable),
        );
        expect(probes, 1);
        expect(world.tokenCalls, 0);
        expect(world.requests, isEmpty);
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.renewalUnavailable,
        );
        expect(provider.snapshot.hasSession, isTrue);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('rt-1'),
        );

        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.renewalUnavailable),
        );
        expect(probes, 1);

        reachable = true;
        current = current.add(const Duration(seconds: 31));
        final response = await provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        expect(response.statusCode, 200);
        expect(probes, 2);
        expect(world.tokenCalls, 1);
        expect(world.toApi().single.headers['authorization'], 'Bearer at-2');
      });
    });

    test('a failed marker write sends nothing and keeps the pair', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));
        world.store.writeError = StateError('keystore unavailable');

        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        expect(world.requests, isEmpty);
        expect(provider.snapshot.state, DecentOAuthSessionState.active);
        expect(provider.snapshot.hasSession, isTrue);

        world.store.writeError = null;
        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.active);
        await restarted.send(() => http.Request('GET', kAccountRequest));
        expect(world.tokenCalls, 1);
        expect(world.toApi().single.headers['authorization'], 'Bearer at-2');
      });
    });

    test('an unpersistable rotated pair requires reauthentication', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));
        world.store.stateWriteFailures['active'] = StateError('disk full');

        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.interrupted,
        );
        expect(world.tokenCalls, 1);
        expect(world.toApi(), isEmpty);

        await pumpEventQueue();
        final stored = world.store.values[kDecentOAuthSessionStoreKey]!;
        expect(stored, contains('"reason":"interrupted"'));
        expect(stored, isNot(contains('rt-1')));
        expect(stored, isNot(contains('rt-2')));

        final restarted = world.start();
        await restarted.load();
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          restarted.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.interrupted,
        );
      });
    });

    test('a superseded active write never invalidates the newer session', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));
        final hold = Completer<void>();
        world.store.stateWriteGates['active'] = hold;
        world.store.stateWriteFailures['active'] = StateError('disk full');

        final sending = provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        await pumpEventQueue();
        expect(world.tokenCalls, 1);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('interrupted'),
        );

        final installing = provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        );
        hold.complete();

        await expectLater(
          sending,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        await installing;
        await pumpEventQueue();

        expect(provider.snapshot.state, DecentOAuthSessionState.active);
        expect(provider.snapshot.identity?.accountId, 'acct-2');
        final stored = world.store.values[kDecentOAuthSessionStoreKey]!;
        expect(stored, contains('"state":"active"'));
        expect(stored, contains('"accountId":"acct-2"'));
        expect(stored, isNot(contains('rt-1')));
        expect(world.toApi(), isEmpty);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.active);
        expect(restarted.snapshot.identity?.accountId, 'acct-2');
      });
    });

    test('concurrent callers share one renewal', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));

        final responses = await Future.wait(<Future<http.Response>>[
          for (var i = 0; i < 3; i++)
            provider.send(() => http.Request('GET', kAccountRequest)),
        ]);
        expect(responses.map((r) => r.statusCode), everyElement(200));
        expect(world.tokenCalls, 1);
        expect(
          world.toApi().map((r) => r.headers['authorization']),
          everyElement('Bearer at-2'),
        );
      });
    });

    test(
      'concurrent 401 responses share one renewal and never replay alone',
      () {
        return run(() async {
          final provider = world.start();
          await provider.install(session());
          final held = Completer<void>();
          world.handler = (request) async {
            if (request.url.toString() == kTokenUrl) return tokenResponse(2);
            if (request.headers['authorization'] == 'Bearer at-1') {
              await held.future;
              return http.Response('', 401);
            }
            return http.Response('ok', 200);
          };

          final notReplayed = provider.send(
            () => http.Request('POST', Uri.parse('$kApiBase/email?subject=a')),
          );
          final replayed = Future.wait(<Future<http.Response>>[
            provider.send(
              () => http.Request('GET', kAccountRequest),
              replaySafe: true,
            ),
            provider.send(
              () => http.Request('GET', kAccountRequest),
              replaySafe: true,
            ),
          ]);
          await pumpEventQueue();
          held.complete();

          expect((await notReplayed).statusCode, 401);
          expect(world.tokenCalls, 0);
          final responses = await replayed;
          expect(responses.map((r) => r.statusCode), everyElement(200));
          expect(world.tokenCalls, 1);
          expect(
            world.toApi().where(
              (r) => r.headers['authorization'] == 'Bearer at-2',
            ),
            hasLength(2),
          );
        });
      },
    );

    test('a late 401 for an older token reuses the current pair', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        final held = Completer<void>();
        final delayed = Uri.parse('$kApiBase/sn');
        world.handler = (request) async {
          final auth = request.headers['authorization'];
          if (request.url.toString() == kTokenUrl) return tokenResponse(2);
          if (request.url == delayed &&
              auth == 'Bearer at-1' &&
              !held.isCompleted) {
            await held.future;
            return http.Response('', 401);
          }
          if (auth == 'Bearer at-1') return http.Response('', 401);
          return http.Response('ok', 200);
        };

        final older = provider.send(
          () => http.Request('GET', delayed),
          replaySafe: true,
        );
        await pumpEventQueue();

        final newer = await provider.send(
          () => http.Request('GET', kAccountRequest),
          replaySafe: true,
        );
        expect(newer.statusCode, 200);
        expect(world.tokenCalls, 1);

        held.complete();
        final response = await older;
        expect(response.statusCode, 200);
        expect(world.tokenCalls, 1);
        expect(
          world.requests
              .where((r) => r.url == delayed)
              .map((r) => r.headers['authorization']),
          <String>['Bearer at-1', 'Bearer at-2'],
        );
      });
    });
  });

  group('invalidation', () {
    test('signOut is locally effective and fences a delayed reply', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        final held = Completer<http.Response>();
        world.handler = (request) async {
          if (request.url.toString() == kLogoutUrl) {
            return http.Response('', 204);
          }
          return held.future;
        };

        final pending = provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        await pumpEventQueue();
        expect(world.toApi(), hasLength(1));

        await provider.signOut();
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.hasSession, isFalse);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );
        expect(
          world.requests.where((r) => r.url.toString() == kLogoutUrl),
          hasLength(1),
        );

        held.complete(http.Response('ok', 200));
        await expectLater(
          pending,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.toApi(), hasLength(1));

        world.store.values['email'] = 'owner@example.com';
        world.store.values['password'] = 'legacy-token';
        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.hasSession, isFalse);
      });
    });

    test('signOut without a reachable server still clears the session', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.handler = (request) async {
          if (request.url.toString() == kLogoutUrl) {
            throw http.ClientException('offline');
          }
          return http.Response('ok', 200);
        };

        await provider.signOut();
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );
      });
    });

    test('a signOut deletion that does not take effect fails explicitly', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.writeError = StateError('disk full');
        world.store.ignoreSessionDelete = true;

        await expectLater(
          provider.signOut(revokeRemotely: false),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.hasSession, isFalse);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.toApi(), isEmpty);
      });
    });

    test('a signOut during renewal is not undone by the refresh result', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));
        final renewal = Completer<http.Response>();
        world.handler = (request) async {
          final url = request.url.toString();
          if (url == kTokenUrl) return renewal.future;
          if (url == kLogoutUrl) return http.Response('', 204);
          return http.Response('ok', 200);
        };

        final sending = provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        await pumpEventQueue();
        expect(world.tokenCalls, 1);

        await provider.signOut();
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);

        renewal.complete(tokenResponse(2));
        await expectLater(
          sending,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(world.toApi(), isEmpty);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
      });
    });

    test('a caller guard stops a request immediately before dispatch', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());

        await expectLater(
          provider.send(
            () => http.Request('GET', kAccountRequest),
            stillAllowed: () => false,
          ),
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        expect(world.requests, isEmpty);
      });
    });

    test('a signOut fences a concurrent install', () {
      return run(() async {
        final provider = world.start();
        final gate = Completer<void>();
        world.store.writeGate = gate;

        final installing = provider.install(
          session(accessToken: 'at-9', refreshToken: 'rt-9'),
        );
        await pumpEventQueue();
        final signingOut = provider.signOut(revokeRemotely: false);
        await pumpEventQueue();
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);

        gate.complete();
        await expectLater(
          installing,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        await signingOut;
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
      });
    });
  });

  group('identity invalidation', () {
    test('an invalidated session cannot be reused or resumed', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());

        await provider.invalidateForReauthentication(expectAccountId: 'acct-1');

        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.rejected,
        );
        expect(provider.snapshot.hasSession, isFalse);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(world.toApi(), isEmpty);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('reauthenticationRequired'),
        );

        final restarted = world.start();
        await restarted.load();
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(restarted.snapshot.hasSession, isFalse);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(world.toApi(), isEmpty);
      });
    });

    test(
      'an answer for a replaced identity never invalidates the successor',
      () {
        return run(() async {
          final provider = world.start();
          await provider.install(session());
          await provider.install(
            session(
              accessToken: 'at-2',
              refreshToken: 'rt-2',
              accountId: 'acct-2',
            ),
          );

          await provider.invalidateForReauthentication(
            expectAccountId: 'acct-1',
          );

          expect(provider.snapshot.state, DecentOAuthSessionState.active);
          expect(provider.snapshot.identity?.accountId, 'acct-2');
          expect(
            world.store.values[kDecentOAuthSessionStoreKey],
            contains('"accountId":"acct-2"'),
          );
          final response = await provider.send(
            () => http.Request('GET', kAccountRequest),
          );
          expect(response.statusCode, 200);
          expect(world.toApi().single.headers['authorization'], 'Bearer at-2');
        });
      },
    );

    test(
      'an invalidation that cannot be written removes the stored session',
      () {
        return run(() async {
          final provider = world.start();
          await provider.install(session());
          world.store.writeError = StateError('disk full');

          await provider.invalidateForReauthentication();

          expect(
            provider.snapshot.state,
            DecentOAuthSessionState.reauthenticationRequired,
          );
          expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);

          final restarted = world.start();
          await restarted.load();
          expect(restarted.snapshot.hasSession, isFalse);
          await expectLater(
            restarted.send(() => http.Request('GET', kAccountRequest)),
            throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
          );
        });
      },
    );

    test('an invalidation that cannot be made durable fails explicitly', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.writeError = StateError('disk full');
        world.store.deleteError = StateError('locked');

        await expectLater(
          provider.invalidateForReauthentication(),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('active'),
        );
      });
    });

    test('an invalidation fences a renewal that is already dispatched', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));
        final renewal = Completer<http.Response>();
        world.handler = (request) async {
          if (request.url.toString() == kTokenUrl) return renewal.future;
          return http.Response('ok', 200);
        };

        final sending = provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        await pumpEventQueue();
        expect(world.tokenCalls, 1);

        await provider.invalidateForReauthentication();
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );

        renewal.complete(tokenResponse(2));
        await expectLater(
          sending,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(world.toApi(), isEmpty);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('reauthenticationRequired'),
        );
      });
    });
  });

  group('install fencing', () {
    test('a withdrawn first install leaves no envelope and no session', () {
      return run(() async {
        final provider = world.start();
        final gate = Completer<void>();
        world.store.writeGate = gate;
        var stillCurrent = true;

        final installing = provider.install(
          session(),
          stillCurrent: () => stillCurrent,
        );
        await pumpEventQueue();
        stillCurrent = false;
        gate.complete();

        await expectLater(
          installing,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(provider.snapshot.state, DecentOAuthSessionState.absent);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
      });
    });

    test('a withdrawn install restores the previous envelope', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        final previous = world.store.values[kDecentOAuthSessionStoreKey];
        final gate = Completer<void>();
        world.store.writeGate = gate;
        var stillCurrent = true;

        final installing = provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
            email: 'other@example.com',
          ),
          stillCurrent: () => stillCurrent,
        );
        await pumpEventQueue();
        stillCurrent = false;
        gate.complete();

        await expectLater(
          installing,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        expect(world.store.values[kDecentOAuthSessionStoreKey], previous);
        expect(provider.snapshot.identity?.accountId, 'acct-1');
        await provider.send(() => http.Request('GET', kAccountRequest));
        expect(world.toApi().last.headers['authorization'], 'Bearer at-1');
      });
    });

    test('a commit that already happened is not reported as withdrawn', () {
      return run(() async {
        final provider = world.start();
        var stillCurrent = true;

        await provider.install(session(), stillCurrent: () => stillCurrent);
        stillCurrent = false;

        expect(provider.snapshot.state, DecentOAuthSessionState.active);
        await provider.send(() => http.Request('GET', kAccountRequest));
        expect(world.toApi().single.headers['authorization'], 'Bearer at-1');
      });
    });
  });

  group('staged installs', () {
    Future<String> envelopeOf(_World scope, DecentOAuthSession value) async {
      await scope.start().install(value);
      return scope.store.values[kDecentOAuthSessionStoreKey]!;
    }

    String stagedRecord(String? previous, String candidate) => jsonEncode(
      <String, Object?>{'v': 1, 'previous': previous, 'candidate': candidate},
    );

    test(
      'an unconfirmed first install leaves no session on the next start',
      () {
        return run(() async {
          world.store.sessionReadBackFaults = 1;
          final provider = world.start();

          await expectLater(
            provider.install(session()),
            throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
          );

          expect(provider.snapshot.state, DecentOAuthSessionState.absent);
          expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
          expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);

          final restarted = world.start();
          await restarted.load();
          expect(restarted.snapshot.state, DecentOAuthSessionState.absent);
          expect(restarted.snapshot.hasSession, isFalse);
          await expectLater(
            restarted.send(() => http.Request('GET', kAccountRequest)),
            throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
          );
          expect(world.requests, isEmpty);
        });
      },
    );

    test(
      'a throwing acknowledgement of a first install is never published',
      () {
        return run(() async {
          world.store.sessionReadBackFaults = 1;
          world.store.sessionReadBackThrows = true;
          final provider = world.start();

          await expectLater(
            provider.install(session()),
            throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
          );

          expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
          expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
          final restarted = world.start();
          await restarted.load();
          expect(restarted.snapshot.state, DecentOAuthSessionState.absent);
          expect(world.requests, isEmpty);
        });
      },
    );

    test('an unconfirmed replacement keeps the previous session', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        final previous = world.store.values[kDecentOAuthSessionStoreKey];
        world.store.sessionReadBackFaults = 1;

        await expectLater(
          provider.install(
            session(
              accessToken: 'at-9',
              refreshToken: 'rt-9',
              accountId: 'acct-2',
              email: 'other@example.com',
            ),
          ),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(provider.snapshot.identity?.accountId, 'acct-1');
        expect(world.store.values[kDecentOAuthSessionStoreKey], previous);
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.active);
        expect(restarted.snapshot.identity?.accountId, 'acct-1');
        await restarted.send(() => http.Request('GET', kAccountRequest));
        expect(world.toApi().single.headers['authorization'], 'Bearer at-1');
      });
    });

    test('a prepared install interrupted around the commit is rolled back', () {
      return run(() async {
        final previous = await envelopeOf(_World(), session());
        final candidate = await envelopeOf(
          _World(),
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
            email: 'other@example.com',
          ),
        );

        for (final stored in <String>[previous, candidate]) {
          final restarted = _World(
            stored: <String, String>{
              kDecentOAuthSessionStoreKey: stored,
              kDecentOAuthSessionStagedStoreKey: stagedRecord(
                previous,
                candidate,
              ),
            },
          );
          final provider = restarted.start();
          await provider.load();

          expect(
            provider.snapshot.state,
            DecentOAuthSessionState.active,
            reason: stored,
          );
          expect(provider.snapshot.identity?.accountId, 'acct-1');
          expect(restarted.store.values[kDecentOAuthSessionStoreKey], previous);
          expect(
            restarted.store.values[kDecentOAuthSessionStagedStoreKey],
            isNull,
          );

          await provider.send(() => http.Request('GET', kAccountRequest));
          expect(
            restarted.toApi().single.headers['authorization'],
            'Bearer at-1',
          );
        }
      });
    });

    test('a prepared install over an interrupted marker never resumes', () {
      return run(() async {
        final previous = jsonEncode(<String, Object?>{
          'v': 1,
          'state': 'interrupted',
          'accountId': 'acct-1',
        });
        final candidate = await envelopeOf(_World(), session());
        final restarted = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: candidate,
            kDecentOAuthSessionStagedStoreKey: stagedRecord(
              previous,
              candidate,
            ),
          },
        );
        final provider = restarted.start();
        await provider.load();

        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.interrupted,
        );
        expect(restarted.store.values[kDecentOAuthSessionStoreKey], previous);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(restarted.requests, isEmpty);
        expect(restarted.tokenCalls, 0);
      });
    });

    test('a prepared install never overrides a later sign-out', () {
      return run(() async {
        final previous = await envelopeOf(_World(), session());
        final candidate = await envelopeOf(
          _World(),
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        );
        final signedOut = _World(
          stored: <String, String>{kDecentOAuthSessionStoreKey: previous},
        );
        await signedOut.start().signOut(revokeRemotely: false);
        final tombstone = signedOut.store.values[kDecentOAuthSessionStoreKey]!;
        expect(tombstone, isNot(previous));

        final restarted = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: tombstone,
            kDecentOAuthSessionStagedStoreKey: stagedRecord(
              previous,
              candidate,
            ),
          },
        );
        final provider = restarted.start();
        await provider.load();

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.hasSession, isFalse);
        expect(restarted.store.values[kDecentOAuthSessionStoreKey], tombstone);
        expect(
          restarted.store.values[kDecentOAuthSessionStagedStoreKey],
          isNull,
        );
      });
    });

    test('an install resolves a prepared record left by a crash', () {
      return run(() async {
        final previous = await envelopeOf(_World(), session());
        final candidate = await envelopeOf(
          _World(),
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        );
        final crashed = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: candidate,
            kDecentOAuthSessionStagedStoreKey: stagedRecord(
              previous,
              candidate,
            ),
          },
        );
        final provider = crashed.start();

        await provider.install(
          session(
            accessToken: 'at-5',
            refreshToken: 'rt-5',
            accountId: 'acct-3',
          ),
        );

        expect(crashed.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        final restarted = crashed.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.active);
        expect(restarted.snapshot.identity?.accountId, 'acct-3');
      });
    });

    test('a sign-out clears a prepared install left by a crash', () {
      return run(() async {
        final previous = await envelopeOf(_World(), session());
        final candidate = await envelopeOf(
          _World(),
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        );
        world.store.values[kDecentOAuthSessionStoreKey] = candidate;
        world.store.values[kDecentOAuthSessionStagedStoreKey] = stagedRecord(
          previous,
          candidate,
        );
        final provider = world.start();

        await provider.signOut(revokeRemotely: false);

        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.hasSession, isFalse);
      });
    });

    Future<DecentOAuthSessionProvider> abandonReplacementOfAccount() async {
      final provider = world.start();
      await provider.install(session());
      world.store.stagedDeleteError = StateError('keychain locked');
      world.store.sessionReadBackFaults = 1;

      await expectLater(
        provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        ),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        contains('"accountId":"acct-1"'),
      );
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNotNull);
      expect(provider.snapshot.identity?.accountId, 'acct-1');
      return provider;
    }

    test('a prepared record never restores a session that was signed out', () {
      return run(() async {
        final provider = await abandonReplacementOfAccount();
        world.store.writeError = StateError('disk full');

        await provider.signOut(revokeRemotely: false);

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.hasSession, isFalse);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(
          world.store.values[kDecentOAuthSessionStagedStoreKey],
          isNotNull,
        );

        world.store.writeError = null;
        world.store.stagedDeleteError = null;
        final restarted = world.start();
        await restarted.load();

        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.hasSession, isFalse);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        expect(
          world.quarantine.values[kDecentOAuthQuarantineStoreKey],
          kDecentOAuthSignedOutStoreRecord,
          reason:
              'the sign-out requirement outlives the tombstone the store '
              'refused to write',
        );
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.toApi(), isEmpty);
        expect(world.tokenCalls, 0);
      });
    });

    test('a prepared record never restores an invalidated session', () {
      return run(() async {
        final provider = await abandonReplacementOfAccount();
        world.store.writeError = StateError('disk full');

        await provider.invalidateForReauthentication();

        expect(provider.snapshot.hasSession, isFalse);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);

        world.store.writeError = null;
        world.store.stagedDeleteError = null;
        final restarted = world.start();
        await restarted.load();

        expect(restarted.snapshot.state, DecentOAuthSessionState.absent);
        expect(restarted.snapshot.hasSession, isFalse);
        expect(world.toApi(), isEmpty);
        expect(world.tokenCalls, 0);
      });
    });

    test('a durable tombstone outranks a prepared record it cannot clear', () {
      return run(() async {
        final provider = await abandonReplacementOfAccount();

        await provider.signOut(revokeRemotely: false);

        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );
        expect(
          world.store.values[kDecentOAuthSessionStagedStoreKey],
          isNotNull,
        );

        world.store.stagedDeleteError = null;
        final restarted = world.start();
        await restarted.load();

        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.hasSession, isFalse);
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.toApi(), isEmpty);
      });
    });

    test('a staged record never reconstitutes a missing envelope', () {
      return run(() async {
        final candidate = await envelopeOf(_World(), session());
        world.store.values[kDecentOAuthSessionStagedStoreKey] = stagedRecord(
          null,
          candidate,
        );
        final provider = world.start();

        await provider.load();

        expect(provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);
      });
    });

    test('an unreadable prepared record fails closed', () {
      return run(() async {
        final candidate = await envelopeOf(_World(), session());
        final restarted = _World(
          stored: <String, String>{
            kDecentOAuthSessionStoreKey: candidate,
            kDecentOAuthSessionStagedStoreKey: '{not json',
          },
        );
        final provider = restarted.start();
        await provider.load();

        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(restarted.requests, isEmpty);
      });
    });
  });

  group('uninstalled record', () {
    test('records an affirmative, credential-free state across a restart', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        expect(provider.snapshot.provesUncommittedInstall, isFalse);

        expect(await provider.prepareUninstalledRecord(), isTrue);

        final stored = world.store.values[kDecentOAuthSessionStoreKey]!;
        expect(stored, contains('neverInstalled'));
        expect(stored, isNot(contains('Token')));
        expect(provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(provider.snapshot.provesUncommittedInstall, isTrue);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.absent);
        expect(restarted.snapshot.provesUncommittedInstall, isTrue);
        expect(restarted.snapshot.hasSession, isFalse);
      });
    });

    test('a stored session is never replaced by the record', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        final stored = world.store.values[kDecentOAuthSessionStoreKey];

        expect(await provider.prepareUninstalledRecord(), isFalse);

        expect(world.store.values[kDecentOAuthSessionStoreKey], stored);
        expect(provider.snapshot.state, DecentOAuthSessionState.active);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);
      });
    });

    test('a withdrawn record is not written', () {
      return run(() async {
        final provider = world.start();
        await provider.load();

        expect(
          await provider.prepareUninstalledRecord(stillCurrent: () => false),
          isFalse,
        );

        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);
      });
    });

    test('a committed install withdraws the record', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        expect(await provider.prepareUninstalledRecord(), isTrue);

        await provider.install(session());

        expect(provider.snapshot.provesUncommittedInstall, isFalse);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          isNot(contains('neverInstalled')),
        );
        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.active);
        expect(restarted.snapshot.provesUncommittedInstall, isFalse);
      });
    });

    test('a sign-out withdraws the record even without a session', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        expect(await provider.prepareUninstalledRecord(), isTrue);

        await provider.signOut();

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);
        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.provesUncommittedInstall, isFalse);
      });
    });

    test('a failed install restores the record and its proof', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        expect(await provider.prepareUninstalledRecord(), isTrue);
        world.store.sessionReadBackFaults = 1;

        await expectLater(
          provider.install(session()),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('neverInstalled'),
        );
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        expect(provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(provider.snapshot.provesUncommittedInstall, isTrue);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.absent);
        expect(restarted.snapshot.provesUncommittedInstall, isTrue);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);
      });
    });
  });

  group('install rollback authority', () {
    test(
      'a rollback that cannot be proven withdraws the record and its proof',
      () {
        return run(() async {
          final provider = world.start();
          await provider.load();
          expect(await provider.prepareUninstalledRecord(), isTrue);
          world.store.sessionReadBackFaults = 1;
          world.store.stateWriteFailureQueue['neverInstalled'] = <Object>[
            StateError('keystore unavailable'),
          ];
          world.store.stateWriteSteps['reauthenticationRequired'] = <String>[
            'before',
          ];

          await expectLater(
            provider.install(session()),
            throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
          );

          expect(
            world.store.values[kDecentOAuthSessionStoreKey],
            isNull,
            reason:
                'the unconfirmed candidate is removed and verified absent, '
                'not left for a later start to read as a session',
          );
          expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
          expect(provider.snapshot.provesUncommittedInstall, isFalse);
          expect(
            provider.snapshot.state,
            DecentOAuthSessionState.reauthenticationRequired,
          );
          expect(
            provider.snapshot.reauthenticationReason,
            DecentOAuthReauthenticationReason.unreadable,
          );
          expect(provider.snapshot.hasSession, isFalse);
          await expectLater(
            provider.send(() => http.Request('GET', kAccountRequest)),
            throwsSessionError(
              DecentOAuthSessionErrorKind.reauthenticationRequired,
            ),
          );
          expect(world.requests, isEmpty);
        });
      },
    );

    test('a staged delete that applied before it failed still proves the '
        'rollback', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        expect(await provider.prepareUninstalledRecord(), isTrue);
        world.store.sessionReadBackFaults = 1;
        world.store.stagedDeleteAppliedThenFailed = true;

        await expectLater(
          provider.install(session()),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('neverInstalled'),
        );
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        expect(provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(provider.snapshot.provesUncommittedInstall, isTrue);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.provesUncommittedInstall, isTrue);
      });
    });

    test('an applied staged delete without a proven primary restore fails '
        'closed', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.sessionReadBackFaults = 1;
        world.store.stateWriteFailureQueue['active'] = <Object>[
          StateError('disk full'),
        ];
        world.store.stagedDeleteAppliedThenFailed = true;

        await expectLater(
          provider.install(
            session(
              accessToken: 'at-9',
              refreshToken: 'rt-9',
              accountId: 'acct-2',
              email: 'other@example.com',
            ),
          ),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        await pumpEventQueue();

        final stored = world.store.values[kDecentOAuthSessionStoreKey]!;
        expect(stored, contains('"reason":"unreadable"'));
        expect(stored, isNot(contains('at-9')));
        expect(stored, isNot(contains('rt-1')));
        expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);
        expect(provider.snapshot.hasSession, isFalse);
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(world.toApi(), isEmpty);

        final restarted = world.start();
        await restarted.load();
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          restarted.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(world.tokenCalls, 0);
        expect(world.toApi(), isEmpty);
      });
    });

    test('a staged record that cannot be read withdraws the proof before any '
        'change', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        expect(await provider.prepareUninstalledRecord(), isTrue);
        final record = world.store.values[kDecentOAuthSessionStoreKey];
        world.store.values[kDecentOAuthSessionStagedStoreKey] = '{not json';

        await expectLater(
          provider.install(session()),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(provider.snapshot.provesUncommittedInstall, isFalse);
        expect(provider.snapshot.state, DecentOAuthSessionState.absent);
        expect(world.store.values[kDecentOAuthSessionStoreKey], record);
        expect(
          world.store.values[kDecentOAuthSessionStagedStoreKey],
          '{not json',
        );
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);
      });
    });

    test('a superseded generation never restores the proof', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        expect(await provider.prepareUninstalledRecord(), isTrue);
        final gate = Completer<void>();
        world.store.writeGate = gate;

        final installing = provider.install(session());
        await pumpEventQueue();
        final signingOut = provider.signOut(revokeRemotely: false);
        await pumpEventQueue();
        gate.complete();

        await expectLater(
          installing,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        await signingOut;
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.provesUncommittedInstall, isFalse);
      });
    });
  });

  group('quarantine', () {
    const quarantineKey = kDecentOAuthQuarantineStoreKey;

    Matcher failsClosedWithoutDispatch() => throwsSessionError(
      DecentOAuthSessionErrorKind.reauthenticationRequired,
    );

    test('a sign-out that can neither write nor remove its tombstone is '
        'quarantined for the next start', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        final previous = world.store.values[kDecentOAuthSessionStoreKey]!;
        world.store.writeError = StateError('disk full');
        world.store.ignoreSessionDelete = true;

        await expectLater(
          provider.signOut(revokeRemotely: false),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.isQuarantined, isTrue);
        expect(
          world.quarantine.values[quarantineKey],
          kDecentOAuthQuarantineRecord,
        );
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          previous,
          reason: 'physical removal of the previous envelope is not claimed',
        );

        final restarted = world.start();
        await restarted.load();
        expect(restarted.isQuarantined, isTrue);
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          restarted.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        expect(restarted.snapshot.hasSession, isFalse);
        expect(restarted.snapshot.provesUncommittedInstall, isFalse);
        expect(await restarted.prepareUninstalledRecord(), isFalse);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          failsClosedWithoutDispatch(),
        );
        expect(world.requests, isEmpty);
        expect(world.tokenCalls, 0);
      });
    });

    test('a refused tombstone whose removal was acknowledged still records '
        'the sign-out for the next start', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.stateWriteSteps['signedOut'] = <String>['before'];

        await provider.signOut(revokeRemotely: false);

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.hasSession, isFalse);
        expect(provider.isQuarantined, isFalse);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(
          world.quarantine.values[quarantineKey],
          kDecentOAuthSignedOutStoreRecord,
        );

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.hasSession, isFalse);
        expect(restarted.snapshot.provesUncommittedInstall, isFalse);
        expect(await restarted.prepareUninstalledRecord(), isFalse);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);
        expect(world.tokenCalls, 0);

        await restarted.install(
          session(accessToken: 'at-9', refreshToken: 'rt-9'),
        );
        expect(restarted.snapshot.state, DecentOAuthSessionState.active);
        expect(
          world.quarantine.values[quarantineKey],
          isNull,
          reason: 'an acknowledged successor install clears the record',
        );
        await restarted.send(() => http.Request('GET', kAccountRequest));
        expect(world.toApi().single.headers['authorization'], 'Bearer at-9');

        final afterInstall = world.start();
        await afterInstall.load();
        expect(afterInstall.snapshot.state, DecentOAuthSessionState.active);
      });
    });

    test('a stored tombstone supersedes a quarantine marker so a later start '
        'still requires fresh authentication', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.quarantine.values[quarantineKey] = kDecentOAuthQuarantineRecord;

        await provider.signOut(revokeRemotely: false);

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.isQuarantined, isFalse);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );
        expect(
          world.quarantine.values[quarantineKey],
          kDecentOAuthSignedOutStoreRecord,
        );

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.hasSession, isFalse);
      });
    });

    test('a sign-out that cannot record the fresh-authentication requirement '
        'reports the storage failure instead of a durable unlink', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.stateWriteSteps['signedOut'] = <String>['before'];
        world.quarantine.writeError = StateError('keychain locked');

        await expectLater(
          provider.signOut(revokeRemotely: false),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.hasSession, isFalse);
        expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
        expect(world.quarantine.values, isEmpty);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.absent);
        expect(restarted.snapshot.hasSession, isFalse);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);
      });
    });

    test('a sign-out never downgrades a marker this build does not '
        'understand', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.quarantine.values[quarantineKey] = 'v9:future';

        await expectLater(
          provider.signOut(revokeRemotely: false),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(world.quarantine.values[quarantineKey], 'v9:future');
        expect(provider.isQuarantined, isTrue);
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );

        final restarted = world.start();
        await restarted.load();
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(restarted.snapshot.hasSession, isFalse);
      });
    });

    test('every store failing leaves no durable marker and only fails closed '
        'in this process', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.writeError = StateError('disk full');
        world.store.ignoreSessionDelete = true;
        world.quarantine.writeError = StateError('keychain locked');

        await expectLater(
          provider.signOut(revokeRemotely: false),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(provider.snapshot.hasSession, isFalse);
        expect(provider.isQuarantined, isFalse);
        expect(world.quarantine.values, isEmpty);
        await expectLater(
          provider.send(() => http.Request('GET', kAccountRequest)),
          throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
        );
        expect(world.requests, isEmpty);
      });
    });

    test('a terminal invalidation that can neither write nor remove is '
        'quarantined for the next start', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.writeError = StateError('disk full');
        world.store.ignoreSessionDelete = true;

        await expectLater(
          provider.invalidateForReauthentication(),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        await pumpEventQueue();

        expect(
          world.quarantine.values[quarantineKey],
          kDecentOAuthQuarantineRecord,
        );
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('"state":"active"'),
          reason: 'physical removal of the previous envelope is not claimed',
        );

        final restarted = world.start();
        await restarted.load();
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          restarted.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        expect(restarted.snapshot.hasSession, isFalse);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          failsClosedWithoutDispatch(),
        );
        expect(world.requests, isEmpty);
        expect(world.tokenCalls, 0);
      });
    });

    test('a rotated pair that applied without confirmation is quarantined when '
        'its invalidation cannot be written either', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session(lifetime: const Duration(seconds: 10)));
        world.store.stateWriteSteps['active'] = <String>['after'];
        world.store.stateWriteSteps['reauthenticationRequired'] = <String>[
          'before',
        ];
        world.store.ignoreSessionDelete = true;

        await expectLater(
          provider.send(
            () => http.Request('GET', kAccountRequest),
            replaySafe: true,
          ),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        await pumpEventQueue();

        expect(
          world.quarantine.values[quarantineKey],
          kDecentOAuthQuarantineRecord,
        );
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('at-2'),
          reason:
              'the unconfirmed rotated pair stays stored, not claimed removed',
        );

        final restarted = world.start();
        await restarted.load();
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(restarted.snapshot.hasSession, isFalse);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          failsClosedWithoutDispatch(),
        );
        expect(world.tokenCalls, 1);
        expect(world.toApi(), isEmpty);
      });
    });

    test('an unprovable rollback of a failed install is quarantined for the '
        'next start', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.store.stateWriteSteps['active'] = <String>['after', 'before'];
        world.store.stateWriteSteps['reauthenticationRequired'] = <String>[
          'before',
        ];
        world.store.stagedDeleteAppliedThenFailed = true;
        world.store.ignoreSessionDelete = true;

        await expectLater(
          provider.install(
            session(
              accessToken: 'at-9',
              refreshToken: 'rt-9',
              accountId: 'acct-2',
              email: 'other@example.com',
            ),
          ),
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );
        await pumpEventQueue();

        expect(
          world.quarantine.values[quarantineKey],
          kDecentOAuthQuarantineRecord,
        );
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('at-9'),
          reason: 'the unconfirmed candidate stays stored, not claimed removed',
        );
        expect(provider.snapshot.hasSession, isFalse);
        expect(provider.snapshot.provesUncommittedInstall, isFalse);

        final restarted = world.start();
        await restarted.load();
        expect(
          restarted.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          restarted.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        expect(restarted.snapshot.provesUncommittedInstall, isFalse);
        expect(await restarted.prepareUninstalledRecord(), isFalse);
        await expectLater(
          restarted.send(() => http.Request('GET', kAccountRequest)),
          failsClosedWithoutDispatch(),
        );
        expect(world.requests, isEmpty);
        expect(world.tokenCalls, 0);
      });
    });

    test('a present or unreadable marker fails closed until a verified install '
        'replaces it', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        world.quarantine.values[quarantineKey] = 'unknown';

        final observed = world.start();
        await observed.load();
        expect(
          observed.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          observed.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        expect(observed.snapshot.provesUncommittedInstall, isFalse);
        await expectLater(
          observed.send(() => http.Request('GET', kAccountRequest)),
          failsClosedWithoutDispatch(),
        );
        expect(world.requests, isEmpty);

        world.quarantine.readError = StateError('keychain locked');
        final unreadable = world.start();
        await unreadable.load();
        expect(
          unreadable.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
        expect(
          unreadable.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.unreadable,
        );
        expect(world.requests, isEmpty);

        world.quarantine.readError = null;
        final recovery = world.start();
        await recovery.load();
        await recovery.install(session());

        expect(recovery.snapshot.state, DecentOAuthSessionState.active);
        expect(recovery.isQuarantined, isFalse);
        expect(world.quarantine.values[quarantineKey], isNull);

        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.active);
        expect(restarted.snapshot.hasSession, isTrue);
        expect(world.quarantine.values[quarantineKey], isNull);
      });
    });

    test('an ordinary install writes no quarantine record', () {
      return run(() async {
        final provider = world.start();
        await provider.load();
        world.quarantine.readKeys.clear();
        await provider.install(session());

        expect(world.quarantine.writes, 0);
        expect(world.quarantine.values, isEmpty);
        expect(
          world.quarantine.readKeys,
          <String>[quarantineKey],
          reason:
              'the marker is observed once before the install mutates, not '
              'again after its commit',
        );
      });
    });

    test('an invalidation queued behind a sign-out never quarantines the '
        'durable sign-out', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session(lifetime: const Duration(seconds: 10)));
        world.store.stateWriteSteps['active'] = <String>['after'];
        world.store.stateWriteSteps['reauthenticationRequired'] = <String>[
          'before',
        ];
        world.store.ignoreSessionDelete = true;

        final sending = provider.send(
          () => http.Request('GET', kAccountRequest),
          replaySafe: true,
        );
        await expectLater(
          sending,
          throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
        );

        world.store.stateWriteSteps.clear();
        world.store.ignoreSessionDelete = false;
        await provider.signOut(revokeRemotely: false);
        await pumpEventQueue();

        expect(world.quarantine.values, isEmpty);
        expect(world.quarantine.writes, 0);
        final restarted = world.start();
        await restarted.load();
        expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(restarted.snapshot.hasSession, isFalse);
      });
    });
  });

  group('guarded installs', () {
    const quarantineKey = kDecentOAuthQuarantineStoreKey;

    /// Leaves the previous envelope and the token-free marker in place exactly
    /// as a start whose invalidation could neither write nor remove it would.
    Future<void> quarantineStoredSession(_World scope) async {
      final installed = scope.start();
      await installed.install(session());
      scope.store.writeError = StateError('disk full');
      scope.store.ignoreSessionDelete = true;
      await expectLater(
        installed.signOut(revokeRemotely: false),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );
      expect(
        scope.quarantine.values[quarantineKey],
        kDecentOAuthQuarantineRecord,
      );
      scope.store.writeError = null;
      scope.store.ignoreSessionDelete = false;
    }

    test('a marker release held past caller cancellation never publishes the '
        'candidate', () async {
      await quarantineStoredSession(world);
      final provider = world.start();
      await provider.load();
      expect(
        provider.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );

      final release = Completer<void>();
      final releasing = Completer<void>();
      world.quarantine.deleteGates[quarantineKey] = release;
      world.quarantine.deleteStarted[quarantineKey] = releasing;
      var stillCurrent = true;
      final installing = provider.install(
        session(accessToken: 'at-9', refreshToken: 'rt-9', accountId: 'acct-2'),
        stillCurrent: () => stillCurrent,
      );
      await releasing.future;
      stillCurrent = false;
      release.complete();

      await expectLater(
        installing,
        throwsSessionError(DecentOAuthSessionErrorKind.superseded),
      );
      expect(provider.snapshot.hasSession, isFalse);
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        isNull,
        reason: 'the unconfirmed candidate is removed, never left to a start',
      );
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);

      final restarted = world.start();
      await restarted.load();
      expect(restarted.snapshot.state, isNot(DecentOAuthSessionState.active));
      expect(restarted.snapshot.hasSession, isFalse);
      await expectLater(
        restarted.send(() => http.Request('GET', kAccountRequest)),
        throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
      );
      expect(world.requests, isEmpty);
    });

    test('a sign-out during a held marker release never reports the install as '
        'committed', () async {
      await quarantineStoredSession(world);
      final provider = world.start();
      await provider.load();

      final release = Completer<void>();
      final releasing = Completer<void>();
      world.quarantine.deleteGates[quarantineKey] = release;
      world.quarantine.deleteStarted[quarantineKey] = releasing;
      final installing = provider.install(
        session(accessToken: 'at-9', refreshToken: 'rt-9', accountId: 'acct-2'),
      );
      await releasing.future;
      final signingOut = provider.signOut(revokeRemotely: false);
      await pumpEventQueue();
      release.complete();

      await expectLater(
        installing,
        throwsSessionError(DecentOAuthSessionErrorKind.superseded),
      );
      await signingOut;
      expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        contains('signedOut'),
      );

      final restarted = world.start();
      await restarted.load();
      expect(restarted.snapshot.state, DecentOAuthSessionState.signedOut);
      expect(restarted.snapshot.hasSession, isFalse);
    });

    test('a marker delete that applied without acknowledgement leaves neither '
        'the candidate nor the rejected blob', () async {
      await quarantineStoredSession(world);
      expect(world.store.values[kDecentOAuthSessionStoreKey], contains('at-1'));
      world.quarantine.deleteAppliedThenFailed.add(quarantineKey);
      final provider = world.start();
      await provider.load();

      await expectLater(
        provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        ),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        isNull,
        reason:
            'neither the unconfirmed candidate nor the rejected blob may '
            'survive as session authority',
      );
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
      expect(provider.snapshot.hasSession, isFalse);

      final restarted = world.start();
      await restarted.load();
      expect(restarted.snapshot.state, DecentOAuthSessionState.absent);
      expect(restarted.snapshot.hasSession, isFalse);
      expect(restarted.snapshot.provesUncommittedInstall, isFalse);
      await expectLater(
        restarted.send(() => http.Request('GET', kAccountRequest)),
        throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
      );
      expect(world.requests, isEmpty);
    });

    test('a marker that cannot be lifted removes the candidate and keeps the '
        'guard', () async {
      await quarantineStoredSession(world);
      world.quarantine.deleteError = StateError('keychain locked');
      final provider = world.start();
      await provider.load();

      await expectLater(
        provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        ),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(world.store.values[kDecentOAuthSessionStoreKey], isNull);
      expect(
        world.quarantine.values[quarantineKey],
        kDecentOAuthQuarantineRecord,
      );
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
      expect(provider.snapshot.hasSession, isFalse);

      final restarted = world.start();
      await restarted.load();
      expect(
        restarted.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );
      expect(
        restarted.snapshot.reauthenticationReason,
        DecentOAuthReauthenticationReason.unreadable,
      );
      await expectLater(
        restarted.send(() => http.Request('GET', kAccountRequest)),
        throwsSessionError(
          DecentOAuthSessionErrorKind.reauthenticationRequired,
        ),
      );
      expect(world.requests, isEmpty);
    });

    test('a guarded install without a published identity writes a token-free '
        'record when its candidate cannot be removed', () async {
      world.quarantine.values[quarantineKey] = kDecentOAuthQuarantineRecord;
      world.quarantine.deleteAppliedThenFailed.add(quarantineKey);
      world.quarantine.writeError = StateError('keychain locked');
      world.store.deleteFailures[kDecentOAuthSessionStoreKey] = StateError(
        'locked',
      );
      final provider = world.start();
      await provider.load();
      expect(provider.snapshot.identity, isNull);

      await expectLater(
        provider.install(session()),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        allOf(
          contains('"state":"reauthenticationRequired"'),
          isNot(contains('at-1')),
          isNot(contains('rt-1')),
          isNot(contains('acct-1')),
        ),
        reason:
            'the candidate is withdrawn with a token-free record, and no '
            'identity is invented from the record that was never published',
      );
      expect(provider.snapshot.hasSession, isFalse);
      expect(provider.snapshot.provesUncommittedInstall, isFalse);

      world.store.deleteFailures.clear();
      final restarted = world.start();
      await restarted.load();
      expect(restarted.snapshot.state, isNot(DecentOAuthSessionState.active));
      expect(restarted.snapshot.hasSession, isFalse);
      expect(restarted.snapshot.identity, isNull);
      await expectLater(
        restarted.send(() => http.Request('GET', kAccountRequest)),
        throwsSessionError(
          DecentOAuthSessionErrorKind.reauthenticationRequired,
        ),
      );
      expect(world.requests, isEmpty);
      expect(world.tokenCalls, 0);
    });

    test('a guarded install with no published identity still publishes its '
        'candidate when nothing fails', () async {
      world.quarantine.values[quarantineKey] = kDecentOAuthQuarantineRecord;
      final provider = world.start();
      await provider.load();
      expect(provider.snapshot.identity, isNull);

      await provider.install(session());

      expect(provider.snapshot.state, DecentOAuthSessionState.active);
      expect(provider.snapshot.identity?.accountId, 'acct-1');
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        allOf(contains('at-1'), isNot(contains('reauthenticationRequired'))),
      );
      expect(world.quarantine.values[quarantineKey], isNull);

      final restarted = world.start();
      await restarted.load();
      expect(restarted.snapshot.state, DecentOAuthSessionState.active);
      await restarted.send(() => http.Request('GET', kAccountRequest));
      expect(world.toApi().single.headers['authorization'], 'Bearer at-1');
    });

    test('a candidate that cannot be removed after a failed release keeps the '
        'guard', () async {
      await quarantineStoredSession(world);
      world.quarantine.deleteAppliedThenFailed.add(quarantineKey);
      world.store.deleteFailures[kDecentOAuthSessionStoreKey] = StateError(
        'locked',
      );
      world.store.stateWriteSteps['reauthenticationRequired'] = <String>[
        'before',
      ];
      final provider = world.start();
      await provider.load();

      await expectLater(
        provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        ),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(
        world.quarantine.values[quarantineKey],
        kDecentOAuthQuarantineRecord,
        reason: 'the quarantine is re-established when the removal fails',
      );
      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        contains('at-9'),
        reason: 'physical removal of the unconfirmed candidate is not claimed',
      );
      expect(provider.snapshot.hasSession, isFalse);

      final restarted = world.start();
      await restarted.load();
      expect(
        restarted.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );
      expect(
        restarted.snapshot.reauthenticationReason,
        DecentOAuthReauthenticationReason.unreadable,
      );
      await expectLater(
        restarted.send(() => http.Request('GET', kAccountRequest)),
        throwsSessionError(
          DecentOAuthSessionErrorKind.reauthenticationRequired,
        ),
      );
      expect(world.tokenCalls, 0);
      expect(world.toApi(), isEmpty);
    });

    test('a failed guarded install never restores the rejected blob', () async {
      await quarantineStoredSession(world);
      world.store.sessionReadBackFaults = 1;
      final provider = world.start();
      await provider.load();

      await expectLater(
        provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        ),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(
        world.store.values[kDecentOAuthSessionStoreKey],
        isNull,
        reason:
            'a blob the marker rejected is never an install rollback '
            'target',
      );
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
      expect(provider.snapshot.hasSession, isFalse);

      final guarded = world.start();
      await guarded.load();
      expect(
        guarded.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );

      world.quarantine.values.remove(quarantineKey);
      final unguarded = world.start();
      await unguarded.load();
      expect(unguarded.snapshot.state, DecentOAuthSessionState.absent);
      await expectLater(
        unguarded.send(() => http.Request('GET', kAccountRequest)),
        throwsSessionError(DecentOAuthSessionErrorKind.notSignedIn),
      );
      expect(world.requests, isEmpty);
    });

    test('an explicit install replaces a quarantined session and lifts the '
        'guard', () async {
      await quarantineStoredSession(world);
      final provider = world.start();
      await provider.load();
      expect(
        provider.snapshot.state,
        DecentOAuthSessionState.reauthenticationRequired,
      );

      await provider.install(
        session(
          accessToken: 'at-9',
          refreshToken: 'rt-9',
          accountId: 'acct-2',
          email: 'other@example.com',
        ),
      );

      expect(provider.snapshot.state, DecentOAuthSessionState.active);
      expect(provider.snapshot.identity?.accountId, 'acct-2');
      expect(provider.isQuarantined, isFalse);
      expect(world.quarantine.values[quarantineKey], isNull);
      expect(world.store.values[kDecentOAuthSessionStagedStoreKey], isNull);
      final stored = world.store.values[kDecentOAuthSessionStoreKey];
      expect(stored, contains('at-9'));
      expect(stored, isNot(contains('at-1')));

      final restarted = world.start();
      await restarted.load();
      expect(restarted.snapshot.state, DecentOAuthSessionState.active);
      expect(restarted.snapshot.identity?.accountId, 'acct-2');
      await restarted.send(() => http.Request('GET', kAccountRequest));
      expect(world.toApi().single.headers['authorization'], 'Bearer at-9');
    });

    test('an install without a marker keeps the previous envelope and observes '
        'the marker once', () async {
      final provider = world.start();
      await provider.install(session());
      final previous = world.store.values[kDecentOAuthSessionStoreKey];
      world.quarantine.readKeys.clear();
      world.store.sessionReadBackFaults = 1;

      await expectLater(
        provider.install(
          session(
            accessToken: 'at-9',
            refreshToken: 'rt-9',
            accountId: 'acct-2',
          ),
        ),
        throwsSessionError(DecentOAuthSessionErrorKind.storageFailure),
      );

      expect(world.store.values[kDecentOAuthSessionStoreKey], previous);
      expect(
        world.quarantine.readKeys,
        <String>[quarantineKey],
        reason:
            'the marker is observed before the first mutation and never '
            'read again for an install that found it absent',
      );
      expect(world.quarantine.values, isEmpty);
      expect(provider.snapshot.identity?.accountId, 'acct-1');

      final restarted = world.start();
      await restarted.load();
      expect(restarted.snapshot.state, DecentOAuthSessionState.active);
      await restarted.send(() => http.Request('GET', kAccountRequest));
      expect(world.toApi().single.headers['authorization'], 'Bearer at-1');
    });
  });

  group('terminal fencing', () {
    test('a terminal refresh rejection fences a held sibling response', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        final siblingUri = Uri.parse('$kApiBase/account');
        final renewalUri = Uri.parse('$kApiBase/sn');
        final held = Completer<http.Response>();
        final dispatched = Completer<void>();
        world.handler = (request) async {
          if (request.url.toString() == kTokenUrl) {
            return http.Response('{"error":"invalid_grant"}', 400);
          }
          if (request.url == siblingUri) {
            dispatched.complete();
            return held.future;
          }
          return http.Response('', 401);
        };

        final sibling = provider.send(() => http.Request('GET', siblingUri));
        await dispatched.future;

        await expectLater(
          provider.send(
            () => http.Request('GET', renewalUri),
            replaySafe: true,
          ),
          throwsSessionError(
            DecentOAuthSessionErrorKind.reauthenticationRequired,
          ),
        );
        expect(
          provider.snapshot.reauthenticationReason,
          DecentOAuthReauthenticationReason.rejected,
        );

        held.complete(http.Response('ok', 200));
        await expectLater(
          sibling,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        expect(world.tokenCalls, 1);
        expect(world.toApi().map((request) => request.url.path), <String>[
          '/support/api/account',
          '/support/api/sn',
        ]);
      });
    });

    test(
      'a final retry 401 keeps its own result and fences a held sibling',
      () {
        return run(() async {
          final provider = world.start();
          await provider.install(session());
          final siblingUri = Uri.parse('$kApiBase/account');
          final renewalUri = Uri.parse('$kApiBase/machines');
          final held = Completer<http.Response>();
          final dispatched = Completer<void>();
          world.handler = (request) async {
            if (request.url.toString() == kTokenUrl) return tokenResponse(2);
            if (request.url == siblingUri) {
              dispatched.complete();
              return held.future;
            }
            return http.Response('', 401);
          };

          final sibling = provider.send(() => http.Request('GET', siblingUri));
          await dispatched.future;

          final rejected = await provider.send(
            () => http.Request('GET', renewalUri),
            replaySafe: true,
          );

          expect(rejected.statusCode, 401);
          expect(world.tokenCalls, 1);
          expect(
            provider.snapshot.reauthenticationReason,
            DecentOAuthReauthenticationReason.rejected,
          );

          held.complete(http.Response('ok', 200));
          await expectLater(
            sibling,
            throwsSessionError(DecentOAuthSessionErrorKind.superseded),
          );
          expect(world.toApi().map((request) => request.url.path), <String>[
            '/support/api/account',
            '/support/api/machines',
            '/support/api/machines',
          ]);
        });
      },
    );
  });

  group('fences and bounds', () {
    test(
      'a rotated token that is rejected again requires reauthentication',
      () {
        return run(() async {
          final provider = world.start();
          await provider.install(session());
          world.handler = (request) async {
            if (request.url.toString() == kTokenUrl) return tokenResponse(2);
            return http.Response('', 401);
          };

          final first = await provider.send(
            () => http.Request('GET', kAccountRequest),
            replaySafe: true,
          );
          expect(first.statusCode, 401);
          expect(world.tokenCalls, 1);

          await expectLater(
            provider.send(
              () => http.Request('GET', kAccountRequest),
              replaySafe: true,
            ),
            throwsSessionError(
              DecentOAuthSessionErrorKind.reauthenticationRequired,
            ),
          );
          expect(world.tokenCalls, 1);
        });
      },
    );

    test('a single rejection after a proactive renewal still rotates once', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(minutes: 59, seconds: 30));

        final healthy = await provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        expect(healthy.statusCode, 200);
        expect(world.tokenCalls, 1);

        world.handler = (request) async {
          if (request.url.toString() == kTokenUrl) return tokenResponse(3);
          return http.Response('', 401);
        };
        final rejected = await provider.send(
          () => http.Request('GET', kAccountRequest),
          replaySafe: true,
        );

        expect(rejected.statusCode, 401);
        expect(world.tokenCalls, 2);
        expect(
          world.toApi().map((request) => request.headers['authorization']),
          <String>['Bearer at-2', 'Bearer at-2', 'Bearer at-3'],
        );
        expect(
          provider.snapshot.state,
          DecentOAuthSessionState.reauthenticationRequired,
        );
      });
    });

    test('a newly issued short-lived pair stays usable inside the leeway', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session(lifetime: const Duration(seconds: 30)));
        world.handler = (request) async {
          if (request.url.toString() == kTokenUrl) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'access_token': 'at-2',
                'refresh_token': 'rt-2',
                'expires_in': 30,
              }),
              200,
            );
          }
          return http.Response('ok', 200);
        };

        final response = await provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        expect(response.statusCode, 200);
        expect(world.tokenCalls, 1);
        expect(world.toApi().single.headers['authorization'], 'Bearer at-2');
        expect(provider.snapshot.state, DecentOAuthSessionState.active);
      });
    });

    test(
      'load does not reapply a stale marker during an in-flight renewal',
      () {
        return run(() async {
          final provider = world.start();
          await provider.install(session());
          current = current.add(const Duration(hours: 2));
          final renewal = Completer<http.Response>();
          world.handler = (request) async {
            if (request.url.toString() == kTokenUrl) return renewal.future;
            return http.Response('ok', 200);
          };

          final sending = provider.send(
            () => http.Request('GET', kAccountRequest),
          );
          await pumpEventQueue();
          expect(world.tokenCalls, 1);
          expect(
            world.store.values[kDecentOAuthSessionStoreKey],
            contains('interrupted'),
          );

          await provider.load();
          expect(provider.snapshot.state, DecentOAuthSessionState.active);
          expect(provider.snapshot.identity?.accountId, 'acct-1');

          renewal.complete(tokenResponse(2));
          expect((await sending).statusCode, 200);
          expect(provider.snapshot.state, DecentOAuthSessionState.active);
          expect(world.toApi().single.headers['authorization'], 'Bearer at-2');
        });
      },
    );

    test('signOut during an interrupted-marker write never refreshes', () {
      return run(() async {
        final provider = world.start();
        await provider.install(session());
        current = current.add(const Duration(hours: 2));
        final gate = Completer<void>();
        world.store.writeGate = gate;

        final sending = provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        await pumpEventQueue();
        final signingOut = provider.signOut(revokeRemotely: false);
        await pumpEventQueue();

        gate.complete();
        await expectLater(
          sending,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );
        await signingOut;
        expect(world.tokenCalls, 0);
        expect(provider.snapshot.state, DecentOAuthSessionState.signedOut);
        expect(
          world.store.values[kDecentOAuthSessionStoreKey],
          contains('signedOut'),
        );
      });
    });

    test('a stale reachability probe cannot restrict a newer session', () {
      final probes = <Completer<bool>>[];
      var probeCount = 0;
      world = _World(
        reachable: () {
          probeCount++;
          final probe = Completer<bool>();
          probes.add(probe);
          return probe.future;
        },
      );
      return run(() async {
        final provider = world.start(cooldown: const Duration(hours: 2));
        await provider.install(session(lifetime: const Duration(seconds: 30)));
        final stale = provider.send(() => http.Request('GET', kAccountRequest));
        await pumpEventQueue();
        expect(probeCount, 1);

        await provider.install(
          session(
            accessToken: 'at-7',
            refreshToken: 'rt-7',
            lifetime: const Duration(minutes: 30),
          ),
        );
        probes[0].complete(false);
        await expectLater(
          stale,
          throwsSessionError(DecentOAuthSessionErrorKind.superseded),
        );

        current = current.add(const Duration(minutes: 31));
        final renewed = provider.send(
          () => http.Request('GET', kAccountRequest),
        );
        await pumpEventQueue();
        expect(probeCount, 2);
        probes[1].complete(true);
        expect((await renewed).statusCode, 200);
        expect(world.tokenCalls, 1);
      });
    });
  });
}
