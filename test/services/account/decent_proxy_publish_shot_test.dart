import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';

import 'decent_proxy_service_test.dart' show FakeCredentialStore;

void main() {
  late FakeCredentialStore store;
  late List<http.Request> sent;
  late List<String> consentCallers;

  setUp(() async {
    store = FakeCredentialStore();
    await store.write(key: 'email', value: 'user@example.com');
    await store.write(key: 'password', value: 'secret');
    sent = [];
    consentCallers = [];
  });

  DecentProxyService build(
    Future<http.Response> Function(http.Request request) upstream,
  ) => DecentProxyService(
    httpClient: http_testing.MockClient((request) {
      sent.add(request);
      return upstream(request);
    }),
    credentialStore: store,
    requireConsent: (caller) async {
      consentCallers.add(caller);
      return true;
    },
  );

  Future<DecentProxyResponse> publish(
    DecentProxyService service, {
    String serial = 'DE1-123',
    String shotId = '1700000000',
    Future<bool> Function()? authorize,
  }) => service.publishShot(
    callerId: 'skin:streamline',
    serial: serial,
    shotId: shotId,
    authorize: authorize ?? () async => true,
  );

  test('sends one fixed share request and skips read consent', () async {
    var authorized = 0;
    final service = build((_) async => http.Response('{"ok":true}', 200));

    final response = await publish(
      service,
      authorize: () async {
        authorized++;
        return true;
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
      publish(
        service,
        authorize: () async => throw ShotPublicationDeniedException(),
      ),
      throwsA(isA<ShotPublicationDeniedException>()),
    );
    await expectLater(
      publish(service, authorize: () async => false),
      throwsA(isA<DecentProxyConsentDeniedException>()),
    );
    expect(sent, isEmpty);
  });

  test('an unlinked account is refused before authorization', () async {
    await store.delete(key: 'email');
    var authorized = false;
    final service = build((request) async => fail('sent ${request.url}'));

    await expectLater(
      publish(
        service,
        authorize: () async {
          authorized = true;
          return true;
        },
      ),
      throwsA(isA<DecentAccountNotLinkedException>()),
    );
    expect(authorized, isFalse);
  });

  for (final (serial, shotId) in [
    ('', '17'),
    ('DE1-123', ''),
    ('DE1/123', '17'),
    ('DE1-123', '17&action=unshare'),
    ('DE1-123', '../shot_upload'),
    ('DE1-123', '1' * 200),
    ('DE1 123', '17'),
  ]) {
    test('rejects serial "$serial" with shot id "$shotId"', () async {
      final service = build((request) async => fail('sent ${request.url}'));

      await expectLater(
        publish(service, serial: serial, shotId: shotId),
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
