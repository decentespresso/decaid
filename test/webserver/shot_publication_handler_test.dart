import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver/request_host.dart'
    show unadmittedHostError;
import 'package:reaprime/src/services/webserver/shot_publication_handler.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../services/account/decent_proxy_service_test.dart'
    show FakeCredentialStore;

const _path = '/api/v1/account/shots/share';
const _validBody = '{"serial":"DE1-123","shotId":"1700000000"}';
const _validUrl = 'https://decentespresso.com/shot/DE1-123/1700000123';
const _connectionInfoKey = 'shelf.io.connection_info';

const _skinCaller = ProxyCaller(
  id: 'skin:streamline',
  scopes: {ProxyTokenService.scopeAccountProxy},
  label: 'Streamline',
);

class _SocketPeer implements HttpConnectionInfo {
  _SocketPeer(String address) : remoteAddress = InternetAddress(address);

  @override
  final InternetAddress remoteAddress;

  @override
  int get remotePort => 51000;

  @override
  int get localPort => 8080;
}

final _loopbackPeer = _SocketPeer('127.0.0.1');

Future<List<String>> _captureLogs(Future<void> Function() action) async {
  final records = <String>[];
  final previousLevel = Logger.root.level;
  Logger.root.level = Level.ALL;
  final subscription = Logger.root.onRecord.listen((record) {
    records.add(
      '${record.message} ${record.error ?? ''} ${record.stackTrace ?? ''}',
    );
  });
  try {
    await action();
  } finally {
    await subscription.cancel();
    Logger.root.level = previousLevel;
  }
  return records;
}

void main() {
  late FakeCredentialStore store;
  late ProxyTokenService tokens;
  late ShotPublicationGrantStore grants;
  late List<http.Request> upstream;
  late Future<http.Response> Function(http.Request) respond;
  late List<ShotPublicationPromptDetails> prompts;
  late Future<ShotPublicationChoice?> Function() answer;
  late Handler handler;

  setUp(() async {
    store = FakeCredentialStore();
    await store.write(key: 'email', value: 'user@example.com');
    await store.write(key: 'password', value: 'secret');
    tokens = ProxyTokenService(skinToken: 'unused');
    tokens.rotateSkinToken(_skinCaller);
    tokens.registerToken(
      'api-token',
      const ProxyCaller(
        id: 'api:client',
        scopes: {
          ProxyTokenService.scopeAccountProxy,
          ProxyTokenService.scopeAccountProxyWrite,
        },
      ),
    );
    grants = ShotPublicationGrantStore(credentialStore: FakeCredentialStore());
    upstream = [];
    respond = (_) async => http.Response('{"url":"$_validUrl"}', 200);
    prompts = [];
    answer = () async => ShotPublicationChoice.publishOnce;

    final proxy = DecentProxyService(
      httpClient: http_testing.MockClient((request) {
        upstream.add(request);
        return respond(request);
      }),
      credentialStore: store,
      requireConsent: (_) async => fail('read consent must not be asked'),
    );
    final authorizer = ShotPublicationAuthorizer(
      grants: grants,
      prompt: (details) {
        prompts.add(details);
        return answer();
      },
      currentAccountId: () async => await store.read(key: 'email'),
      accountGeneration: () => 1,
      resolveToken: tokens.validate,
      activeHostView: () => const ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: 'install-1',
        port: 3001,
        servingGeneration: 1,
      ),
    );
    final service = ShotPublicationService(
      authorizer: authorizer,
      proxy: proxy,
    );
    final app = Router().plus;
    ShotPublicationHandler(service: service).addRoutes(app);
    handler = buildWebServerHandler(
      app.call,
      proxyTokenService: tokens,
      browserOrigins: ExtensionManagementBrowserOrigins(
        apiListenerPort: () => 8080,
        pagePorts: () => const {3001},
        deviceAddresses: () async => const {'192.168.50.20'},
      ),
      admissionGate: AdmissionGate(
        globalConcurrent: 512,
        perClientConcurrent: 512,
        globalRate: 100000,
        perClientRate: 100000,
        maxTrackedClients: 16,
      ),
    );
  });

  Future<Response> post({
    String? token,
    String body = _validBody,
    Map<String, String> headers = const {},
    Map<String, Object> context = const {},
  }) async => handler(
    Request(
      'POST',
      Uri.parse('http://localhost:8080$_path'),
      body: body,
      headers: {
        'content-type': 'application/json',
        'authorization': 'Bearer ${token ?? tokens.skinToken}',
        ...headers,
      },
      context: context,
    ),
  );

  Future<(int, Map<String, dynamic>)> decoded(Future<Response> future) async {
    final response = await future;
    return (
      response.statusCode,
      jsonDecode(await response.readAsString()) as Map<String, dynamic>,
    );
  }

  test('publishes an approved shot and returns its public URL', () async {
    final (status, body) = await decoded(post());

    expect(status, 200);
    expect(body, {'shared': true, 'url': _validUrl});
    expect(upstream.single.url.queryParameters, {
      'action': 'share',
      'sn': 'DE1-123',
      'id': '1700000000',
    });
    expect(prompts.single.skinLabel, 'Streamline');
    expect(prompts.single.offerAlwaysAllow, isFalse);
  });

  test('preserves a valid plain-text upstream URL', () async {
    respond = (_) async => http.Response('  $_validUrl\n', 200);

    final (status, body) = await decoded(post());

    expect(status, 200);
    expect(body, {'shared': true, 'url': _validUrl});
    expect(upstream, hasLength(1));
    expect(prompts, hasLength(1));
  });

  for (final (label, response, leaked) in [
    ('missing', http.Response('{"ok":true}', 200), null),
    ('null', http.Response('{"url":null}', 200), null),
    ('malformed', http.Response('{"url":"not a url"}', 200), 'not a url'),
    (
      'untrusted host',
      http.Response(
        '{"url":"https://evil.example/shot/DE1-123/1700000123"}',
        200,
      ),
      'https://evil.example/shot/DE1-123/1700000123',
    ),
    (
      'insecure scheme',
      http.Response(
        '{"url":"http://decentespresso.com/shot/DE1-123/1700000123"}',
        200,
      ),
      'http://decentespresso.com/shot/DE1-123/1700000123',
    ),
    (
      'dot segment',
      http.Response(
        '{"url":"https://decentespresso.com/shot/DE1-123/.."}',
        200,
      ),
      'https://decentespresso.com/shot/DE1-123/..',
    ),
    (
      'consecutive dots',
      http.Response(
        '{"url":"https://decentespresso.com/shot/DE1-123/a..b"}',
        200,
      ),
      'a..b',
    ),
    ('invalid UTF-8', http.Response.bytes([0xff, 0xfe, 0x7b], 200), null),
  ]) {
    test('an upstream 2xx with $label link returns outcome_unknown', () async {
      respond = (_) async => response;

      final logs = await _captureLogs(() async {
        final (status, body) = await decoded(post());

        expect(status, 502);
        expect(body['code'], 'outcome_unknown');
        expect(body['error'], contains('may already be public'));
        expect(body.containsKey('url'), isFalse);
        if (leaked != null) expect(jsonEncode(body), isNot(contains(leaked)));
      });

      expect(upstream, hasLength(1));
      expect(prompts, hasLength(1));
      if (leaked != null) {
        for (final line in logs) {
          expect(line, isNot(contains(leaked)));
        }
      }
    });
  }

  test('missing and unknown tokens are refused', () async {
    final missing = await handler(
      Request('POST', Uri.parse('http://localhost:8080$_path'), body: '{}'),
    );
    expect(missing.statusCode, 401);
    expect((await post(token: 'nope')).statusCode, 401);
    expect(upstream, isEmpty);
    expect(prompts, isEmpty);
  });

  test('an API-client token cannot publish', () async {
    final (status, body) = await decoded(post(token: 'api-token'));

    expect(status, 403);
    expect(body['code'], 'not_permitted');
    expect(upstream, isEmpty);
    expect(prompts, isEmpty);
  });

  for (final body in [
    'not json',
    '[]',
    '{}',
    '{"serial":"DE1-123"}',
    '{"serial":"DE1-123","shotId":17}',
    '{"serial":"DE1-123","shotId":"17","action":"unshare"}',
    '{"serial":"DE1-123","shotId":"17","path":"support/api/shot_upload"}',
    '{"serial":"DE1/123","shotId":"17"}',
    '{"serial":"DE1-123","shotId":"17&action=unshare"}',
  ]) {
    test('rejects body $body without prompting', () async {
      final (status, decodedBody) = await decoded(post(body: body));

      expect(status, 400);
      expect(decodedBody['code'], 'invalid_request');
      expect(upstream, isEmpty);
      expect(prompts, isEmpty);
    });
  }

  test('a denied publication never reaches upstream', () async {
    answer = () async => ShotPublicationChoice.deny;

    final (status, body) = await decoded(post());

    expect(status, 403);
    expect(body['code'], 'denied');
    expect(upstream, isEmpty);
  });

  test('no confirmation UI fails closed', () async {
    answer = () async => throw ShotPublicationUnavailableException();

    final (status, body) = await decoded(post());

    expect(status, 503);
    expect(body['code'], 'confirmation_unavailable');
    expect(upstream, isEmpty);
  });

  test('a second request while confirming is refused', () async {
    final pending = Completer<ShotPublicationChoice?>();
    answer = () => pending.future;

    final first = post();
    await Future<void>.delayed(Duration.zero);
    final (status, body) = await decoded(post());
    pending.complete(ShotPublicationChoice.publishOnce);

    expect(status, 429);
    expect(body['code'], 'busy');
    expect((await first).statusCode, 200);
    expect(upstream, hasLength(1));
  });

  test('an unlinked account is refused before prompting', () async {
    await store.delete(key: 'email');

    final (status, body) = await decoded(post());

    expect(status, 412);
    expect(body['code'], 'account_not_linked');
    expect(prompts, isEmpty);
  });

  test('an unknown shot maps to shot_not_found', () async {
    respond = (_) async => http.Response('not found', 404);

    final (status, body) = await decoded(post());

    expect(status, 404);
    expect(body['code'], 'shot_not_found');
  });

  test('a rejected upstream credential maps to account_auth_invalid', () async {
    respond = (_) async => http.Response('unauthorized', 401);

    final (status, body) = await decoded(post());

    expect(status, 412);
    expect(body['code'], 'account_auth_invalid');
  });

  test('an upstream failure is reported once, not retried', () async {
    respond = (_) async => http.Response('boom', 500);

    final (status, body) = await decoded(post());

    expect(status, 502);
    expect(body['code'], 'upstream_error');
    expect(body['upstreamStatus'], 500);
    expect(upstream, hasLength(1));
  });

  test('an interrupted request reports an unknown outcome', () async {
    respond = (_) async => throw const SocketException('reset');

    final (status, body) = await decoded(post());

    expect(status, 502);
    expect(body['code'], 'outcome_unknown');
    expect(upstream, hasLength(1));
  });

  test(
    'HTTP cannot exercise a persistent grant or claim host authority',
    () async {
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'user@example.com',
        installationId: 'install-1',
      );

      expect(
        (await post(headers: {'x-decent-skin-context': 'nonce-1'})).statusCode,
        200,
      );
      expect(prompts, hasLength(1));
      expect(prompts.single.offerAlwaysAllow, isFalse);
      expect(upstream, hasLength(1));

      answer = () async => ShotPublicationChoice.alwaysAllow;
      expect((await post()).statusCode, 200);
      expect(prompts, hasLength(2));
      expect(prompts.last.offerAlwaysAllow, isFalse);
      expect(await grants.list('user@example.com'), hasLength(1));
    },
  );

  test('HTTP Always allow cannot create a persistent grant', () async {
    answer = () async => ShotPublicationChoice.alwaysAllow;

    final (status, body) = await decoded(post());

    expect(status, 200);
    expect(body['shared'], isTrue);
    expect(prompts.single.offerAlwaysAllow, isFalse);
    expect(await grants.list('user@example.com'), isEmpty);
    expect(
      await grants.has('skin:streamline', 'install-1', 'user@example.com'),
      isFalse,
    );
  });

  test('HTTP denial sends nothing even with an active grant', () async {
    await grants.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'user@example.com',
      installationId: 'install-1',
    );
    answer = () async => ShotPublicationChoice.deny;

    final (status, body) = await decoded(post());

    expect(status, 403);
    expect(body['code'], 'denied');
    expect(upstream, isEmpty);
    expect(prompts.single.offerAlwaysAllow, isFalse);
    expect(await grants.list('user@example.com'), hasLength(1));
  });

  test('an admitted local skin browser origin may publish', () async {
    final (status, body) = await decoded(
      post(
        headers: {'host': 'localhost:8080', 'origin': 'http://localhost:3001'},
        context: {_connectionInfoKey: _loopbackPeer},
      ),
    );

    expect(status, 200);
    expect(body['shared'], isTrue);
    expect(upstream, hasLength(1));
    expect(prompts, hasLength(1));
  });

  for (final origin in [
    'https://evil.example',
    'http://evil.example:3001',
    'http://localhost:9999',
  ]) {
    test(
      'a foreign browser origin $origin is refused before any share call',
      () async {
        final response = await post(
          headers: {'host': 'localhost:8080', 'origin': origin},
          context: {_connectionInfoKey: _loopbackPeer},
        );

        expect(response.statusCode, 403);
        final body =
            jsonDecode(await response.readAsString()) as Map<String, dynamic>;
        expect(body['error'], crossOriginRequestError);
        expect(upstream, isEmpty);
        expect(prompts, isEmpty);
      },
    );
  }

  test('a foreign Host cannot publish from a local skin origin', () async {
    final response = await post(
      headers: {'host': 'evil.example:8080', 'origin': 'http://localhost:3001'},
      context: {_connectionInfoKey: _loopbackPeer},
    );

    expect(response.statusCode, 403);
    final body =
        jsonDecode(await response.readAsString()) as Map<String, dynamic>;
    expect(body['error'], unadmittedHostError);
    expect(upstream, isEmpty);
    expect(prompts, isEmpty);
  });
}
