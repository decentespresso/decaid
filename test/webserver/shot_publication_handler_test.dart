import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver/shot_publication_handler.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../services/account/decent_proxy_service_test.dart'
    show FakeCredentialStore;

const _path = '/api/v1/account/shots/share';
const _validBody = '{"serial":"DE1-123","shotId":"1700000000"}';

void main() {
  late FakeCredentialStore store;
  late ProxyTokenService tokens;
  late ShotPublicationGrantStore grants;
  late SkinHostContextRegistry contexts;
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
    tokens.rotateSkinToken(
      const ProxyCaller(
        id: 'skin:streamline',
        scopes: {ProxyTokenService.scopeAccountProxy},
        label: 'Streamline',
      ),
    );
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
    contexts = SkinHostContextRegistry();
    upstream = [];
    respond = (_) async => http.Response(
      '{"url":"https://decentespresso.com/shot/DE1-123/1700000123"}',
      200,
    );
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
      contexts: contexts,
      prompt: (details) {
        prompts.add(details);
        return answer();
      },
      currentAccountId: () async => await store.read(key: 'email'),
      activeSkinPort: () => 3001,
      resolveToken: tokens.validate,
    );
    final app = Router().plus;
    ShotPublicationHandler(proxy: proxy, authorizer: authorizer).addRoutes(app);
    handler = const Pipeline()
        .addMiddleware(shotPublicationAuthMiddleware(tokens))
        .addMiddleware(extensionManagementAuthMiddleware(tokens))
        .addHandler(app.call);
  });

  Future<Response> post({
    String? token,
    String body = _validBody,
    Map<String, String> headers = const {},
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
    expect(body['url'], 'https://decentespresso.com/shot/DE1-123/1700000123');
    expect(upstream.single.url.queryParameters, {
      'action': 'share',
      'sn': 'DE1-123',
      'id': '1700000000',
    });
    expect(prompts.single.skinLabel, 'Streamline');
  });

  test('a success without a recognisable URL returns a null url', () async {
    respond = (_) async =>
        http.Response('{"url":"https://evil.example/shot/1/2"}', 200);

    final (status, body) = await decoded(post());

    expect(status, 200);
    expect(body['shared'], isTrue);
    expect(body['url'], isNull);
  });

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

  test('a persistent grant publishes from the embedded skin only', () async {
    await grants.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'user@example.com',
    );
    contexts.register('nonce-1', 3001);

    expect(
      (await post(headers: {'x-decent-skin-context': 'nonce-1'})).statusCode,
      200,
    );
    expect(prompts, isEmpty);

    expect((await post()).statusCode, 200);
    expect(prompts, hasLength(1));
  });
}
