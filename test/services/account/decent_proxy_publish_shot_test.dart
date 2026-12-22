import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';

import 'decent_proxy_service_test.dart' show FakeCredentialStore;

const _skin = ProxyCaller(
  id: 'skin:streamline',
  scopes: {ProxyTokenService.scopeAccountProxy},
  label: 'Streamline',
);

void main() {
  late FakeCredentialStore store;
  late List<http.Request> sent;
  late List<String> consentCallers;
  late ShotPublicationGrantStore grants;
  late Map<String, ProxyCaller> tokens;
  late String? accountId;
  late int accountGeneration;
  late Future<ShotPublicationChoice?> Function() answer;

  setUp(() async {
    store = FakeCredentialStore();
    await store.write(key: 'email', value: 'user@example.com');
    await store.write(key: 'password', value: 'secret');
    sent = [];
    consentCallers = [];
    grants = ShotPublicationGrantStore(credentialStore: FakeCredentialStore());
    tokens = {'skin-token': _skin};
    accountId = 'acct-1';
    accountGeneration = 1;
    answer = () async => ShotPublicationChoice.publishOnce;
  });

  DecentProxyService build(
    Future<http.Response> Function(http.Request request) upstream,
  ) => DecentProxyService(
    httpClient: http_testing.MockClient((request) {
      sent.add(request);
      return upstream(request);
    }),
    credentialStore: store,
    authenticationGeneration: () => accountGeneration,
    requireConsent: (caller) async {
      consentCallers.add(caller);
      return true;
    },
  );

  ShotPublicationAuthorizer authorizer() => ShotPublicationAuthorizer(
    grants: grants,
    prompt: (_) => answer(),
    currentAccountId: () async => accountId,
    accountGeneration: () => accountGeneration,
    resolveToken: (token) => tokens[token],
    activeHostView: () => null,
  );

  Future<ShotPublicationAuthorization> mint({
    String shotId = '1700000000',
    String serial = 'DE1-123',
  }) => authorizer().authorizeFromHttp(
    token: 'skin-token',
    callerId: 'skin:streamline',
    serial: serial,
    shotId: shotId,
  );

  Future<DecentProxyResponse> publish(
    DecentProxyService service, {
    String serial = 'DE1-123',
    String shotId = '1700000000',
    Future<ShotPublicationAuthorization> Function()? authorize,
  }) async {
    final authorization = await mint(shotId: shotId, serial: serial);
    return service.publishShot(
      callerId: 'skin:streamline',
      serial: serial,
      shotId: shotId,
      authorize: authorize ?? () async => authorization,
    );
  }

  test('sends one fixed share request and skips read consent', () async {
    var authorized = 0;
    final service = build((_) async => http.Response('{"ok":true}', 200));
    final authorization = await mint();

    final response = await service.publishShot(
      callerId: 'skin:streamline',
      serial: 'DE1-123',
      shotId: '1700000000',
      authorize: () async {
        authorized++;
        return authorization;
      },
    );

    expect(response.statusCode, 200);
    expect(authorized, 1);
    expect(consentCallers, isEmpty);
    final request = sent.single;
    expect(request.method, 'POST');
    expect(
      request.url.toString(),
      'https://decentespresso.com/support/api/shot_share'
      '?action=share&sn=DE1-123&id=1700000000',
    );
    expect(request.bodyBytes, isEmpty);
    expect(request.headers['authorization'], startsWith('Basic '));
  });

  test('an authorization failure never reaches upstream', () async {
    final service = build((request) async => fail('sent ${request.url}'));

    await expectLater(
      service.publishShot(
        callerId: 'skin:streamline',
        serial: 'DE1-123',
        shotId: '1700000000',
        authorize: () async => throw ShotPublicationDeniedException(),
      ),
      throwsA(isA<ShotPublicationDeniedException>()),
    );
    expect(sent, isEmpty);
  });

  test('a mismatched or reused authorization never reaches upstream', () async {
    final denied = authorizer();
    await expectLater(
      build((request) async => fail('sent ${request.url}')).publishShot(
        callerId: 'skin:other',
        serial: 'DE1-123',
        shotId: '1700000000',
        authorize: () async => denied.authorizeFromHttp(
          token: 'skin-token',
          callerId: 'skin:streamline',
          serial: 'DE1-123',
          shotId: '1700000000',
        ),
      ),
      throwsA(isA<ShotPublicationChangedException>()),
    );

    final authorization = await mint();
    final service = build((_) async => http.Response('{"ok":true}', 200));
    await service.publishShot(
      callerId: 'skin:streamline',
      serial: 'DE1-123',
      shotId: '1700000000',
      authorize: () async => authorization,
    );
    expect(sent, hasLength(1));
    await expectLater(
      service.publishShot(
        callerId: 'skin:streamline',
        serial: 'DE1-123',
        shotId: '1700000000',
        authorize: () async => authorization,
      ),
      throwsA(isA<ShotPublicationChangedException>()),
    );
    expect(sent, hasLength(1));
  });

  test(
    'an authorization invalidated before dispatch never reaches upstream',
    () async {
      final service = build((request) async => fail('sent ${request.url}'));
      final authorization = await mint();
      accountGeneration = 2;

      await expectLater(
        service.publishShot(
          callerId: 'skin:streamline',
          serial: 'DE1-123',
          shotId: '1700000000',
          authorize: () async => authorization,
        ),
        throwsA(isA<ShotPublicationChangedException>()),
      );
      expect(sent, isEmpty);
    },
  );

  test('an unlinked account is refused before authorization', () async {
    await store.delete(key: 'email');
    var authorized = false;
    final service = build((request) async => fail('sent ${request.url}'));

    await expectLater(
      publish(
        service,
        authorize: () async {
          authorized = true;
          return mint();
        },
      ),
      throwsA(isA<DecentAccountNotLinkedException>()),
    );
    expect(authorized, isFalse);
  });

  test('accepts the documented identifier bounds', () async {
    final service = build((_) async => http.Response('{"ok":true}', 200));
    final serial = 'A${'b' * 62}-';
    final shotId = 'A${'0' * 125}.-';

    final response = await publish(service, serial: serial, shotId: shotId);

    expect(response.statusCode, 200);
    expect(sent.single.url.queryParameters, {
      'action': 'share',
      'sn': serial,
      'id': shotId,
    });
  });

  for (final (serial, shotId) in [
    ('', '17'),
    ('DE1-123', ''),
    ('DE1/123', '17'),
    ('-DE1', '17'),
    ('DE1_123', '17'),
    ('A' * 65, '17'),
    ('DE1-123', '17&action=unshare'),
    ('DE1-123', '../shot_upload'),
    ('DE1-123', '..'),
    ('DE1-123', 'a..b'),
    ('DE1-123', '1' * 129),
    ('DE1-123', '1' * 200),
    ('DE1 123', '17'),
  ]) {
    test('rejects serial "$serial" with shot id "$shotId"', () async {
      final service = build((request) async => fail('sent ${request.url}'));

      await expectLater(
        service.publishShot(
          callerId: 'skin:streamline',
          serial: serial,
          shotId: shotId,
          authorize: () async => fail('authorization must not be requested'),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(sent, isEmpty);
    });
  }

  test('a failed request is not retried', () async {
    final service = build((_) async => throw const SocketException('reset'));

    await expectLater(publish(service), throwsA(isA<SocketException>()));
    expect(sent, hasLength(1));
  });

  test('an upstream error status is relayed once', () async {
    final service = build((_) async => http.Response('nope', 500));

    final response = await publish(service);

    expect(response.statusCode, 500);
    expect(sent, hasLength(1));
  });
}
