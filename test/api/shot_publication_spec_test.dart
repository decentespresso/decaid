import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/services/webserver/bounded_request_body.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver/request_host.dart'
    show unadmittedHostError;
import 'package:reaprime/src/services/webserver/shot_publication_handler.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';
import 'package:yaml/yaml.dart';

import '../services/account/decent_proxy_service_test.dart'
    show FakeCredentialStore;

const _path = '/api/v1/account/shots/share';
const _validBody = '{"serial":"DE1-123","shotId":"1700000000"}';
const _validUrl = 'https://decentespresso.com/shot/DE1-123/1700000123';
const _serialPattern = r'^[A-Za-z0-9][A-Za-z0-9-]{0,63}$';
const _shotIdPattern = r'^(?!.*\.\.)[A-Za-z0-9_.:-]{1,128}$';
const _publicUrlPattern =
    r'^https://decentespresso\.com/shot/[A-Za-z0-9][A-Za-z0-9-]{0,63}/'
    r'(?!\.{1,2}$)(?!.*\.\.)[A-Za-z0-9_.:-]{1,128}$';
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

String _paddedBody(int bytes) {
  final baseBytes = utf8.encode(_validBody).length;
  return '$_validBody${' ' * (bytes - baseBytes)}';
}

class _SpecHarness {
  _SpecHarness(
    this.store,
    this.tokens,
    this.grants,
    this.upstream,
    this.prompts,
  );

  final FakeCredentialStore store;
  final ProxyTokenService tokens;
  final ShotPublicationGrantStore grants;
  final List<http.Request> upstream;
  final List<ShotPublicationPromptDetails> prompts;
  Future<http.Response> Function(http.Request) respond = (_) async =>
      http.Response('{"url":"$_validUrl"}', 200);
  Future<ShotPublicationChoice?> Function() answer = () async =>
      ShotPublicationChoice.publishOnce;
  late final Handler handler;

  static Future<_SpecHarness> create({bool linked = true}) async {
    final store = FakeCredentialStore();
    if (linked) {
      await store.write(key: 'email', value: 'user@example.com');
      await store.write(key: 'password', value: 'secret');
    }
    final tokens = ProxyTokenService(skinToken: 'unused')
      ..rotateSkinToken(_skinCaller);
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
    tokens.registerToken(
      'plugin-token',
      const ProxyCaller(
        id: 'plugin:shot-upload',
        scopes: {ProxyTokenService.scopeAccountProxy},
      ),
    );
    final harness = _SpecHarness(
      store,
      tokens,
      ShotPublicationGrantStore(credentialStore: FakeCredentialStore()),
      [],
      [],
    );
    final proxy = DecentProxyService(
      httpClient: http_testing.MockClient((request) {
        harness.upstream.add(request);
        return harness.respond(request);
      }),
      credentialStore: store,
      requireConsent: (_) async => fail('read consent must not be asked'),
    );
    final authorizer = ShotPublicationAuthorizer(
      grants: harness.grants,
      prompt: (details) {
        harness.prompts.add(details);
        return harness.answer();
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
    harness.handler = buildWebServerHandler(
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
    return harness;
  }

  Future<Response> post({
    String? token,
    bool includeAuth = true,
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
        if (includeAuth) 'authorization': 'Bearer ${token ?? tokens.skinToken}',
        ...headers,
      },
      context: context,
    ),
  );
}

YamlMap _schema(YamlMap spec, String name) =>
    ((spec['components'] as YamlMap)['schemas'] as YamlMap)[name] as YamlMap;

YamlMap _responseDefinition(YamlMap operation, String status) {
  final definition = (operation['responses'] as YamlMap)[status];
  expect(
    definition,
    isA<YamlMap>(),
    reason: 'status $status is not documented in OpenAPI',
  );
  return definition as YamlMap;
}

YamlMap _jsonSchema(YamlMap definition) {
  final content = definition['content'];
  expect(content, isA<YamlMap>());
  final media = (content as YamlMap)['application/json'];
  expect(media, isA<YamlMap>());
  final schema = (media as YamlMap)['schema'];
  expect(schema, isA<YamlMap>());
  return schema as YamlMap;
}

Future<Map<String, dynamic>> _jsonBody(Response response) async =>
    (jsonDecode(await response.readAsString()) as Map).cast<String, dynamic>();

YamlMap _typedErrorSchema(YamlMap operation, int status) {
  final schema = _jsonSchema(_responseDefinition(operation, '$status'));
  final ref = schema[r'$ref'];
  if (ref != null) {
    expect(ref, '#/components/schemas/ShotPublicationError');
    return schema;
  }
  final alternatives = schema['oneOf'];
  expect(alternatives, isA<YamlList>());
  return (alternatives as YamlList).cast<YamlMap>().singleWhere(
    (alternative) =>
        alternative[r'$ref'] == '#/components/schemas/ShotPublicationError',
  );
}

Future<Map<String, dynamic>> _expectError(
  Response response, {
  required YamlMap spec,
  required YamlMap operation,
  required int status,
  required String code,
  int? upstreamStatus,
}) async {
  final schema = _typedErrorSchema(operation, status);
  expect(schema[r'$ref'], '#/components/schemas/ShotPublicationError');
  final errorSchema = _schema(spec, 'ShotPublicationError');
  expect((errorSchema['required'] as YamlList).toSet(), {'error', 'code'});
  final properties = errorSchema['properties'] as YamlMap;
  expect((properties['code'] as YamlMap)['enum'], contains(code));
  final body = await _jsonBody(response);
  expect(response.statusCode, status);
  expect(
    body.keys.toSet().difference({'error', 'code', 'upstreamStatus'}),
    isEmpty,
  );
  expect(body['error'], isA<String>());
  expect(body['error'], isNotEmpty);
  expect(body['code'], code);
  if (upstreamStatus != null) {
    expect((properties['upstreamStatus'] as YamlMap)['type'], 'integer');
    expect(body['upstreamStatus'], upstreamStatus);
  }
  return body;
}

Future<void> _expectSharedBodyError(
  Response response, {
  required YamlMap operation,
  required int status,
}) async {
  final schema = _jsonSchema(_responseDefinition(operation, '$status'));
  final properties = schema['properties'] as YamlMap;
  final example = (properties['error'] as YamlMap)['example'];
  expect(example, isA<String>());
  expect(schema['required'], ['error']);
  expect(schema['additionalProperties'], isFalse);
  final body = await _jsonBody(response);
  expect(response.statusCode, status);
  expect(body, {'error': example});
}

Future<Map<String, dynamic>> _expectPublished(
  Response response, {
  required YamlMap operation,
  String? expectedUrl,
}) async {
  final schema = _jsonSchema(_responseDefinition(operation, '200'));
  final properties = schema['properties'] as YamlMap;
  final pattern = (properties['url'] as YamlMap)['pattern'] as String;
  final body = await _jsonBody(response);
  expect(response.statusCode, 200);
  expect(body.keys.toSet(), {'shared', 'url'});
  expect(body['shared'], isTrue);
  expect(body['url'], isA<String>());
  expect(RegExp(pattern).hasMatch(body['url'] as String), isTrue);
  if (expectedUrl != null) expect(body['url'], expectedUrl);
  return body;
}

void main() {
  final spec =
      loadYaml(File('assets/api/rest_v1.yml').readAsStringSync()) as YamlMap;
  final paths = spec['paths'] as YamlMap;
  final pathItem = paths[_path] as YamlMap;
  final operation = pathItem['post'] as YamlMap;
  final responses = operation['responses'] as YamlMap;
  final errorSchema = _schema(spec, 'ShotPublicationError');

  test('the route, method, security and caller rules match OpenAPI', () {
    expect(shotPublicationRoute, _path);
    expect(pathItem.keys.map((key) => '$key'), ['post']);
    expect(operation['tags'], ['Account']);
    expect(operation['security'], [
      {'skinToken': []},
    ]);
    final schemes =
        (spec['components'] as YamlMap)['securitySchemes'] as YamlMap;
    final skinToken = schemes['skinToken'] as YamlMap;
    expect(skinToken['type'], 'http');
    expect(skinToken['scheme'], 'bearer');
    final description = operation['description'] as String;
    expect(description, contains('confirmation-only'));
    expect(description, contains('Always allow'));
    expect(description, contains('never retried'));
    expect(description, contains('outcome_unknown'));
    expect(description, contains('403'));
  });

  test('the request body schema matches the exact fields and patterns', () {
    final requestBody = operation['requestBody'] as YamlMap;
    expect(requestBody['required'], isTrue);
    expect(requestBody['description'], contains('1,024'));
    expect(requestBody['description'], contains('10-second'));
    final media =
        (requestBody['content'] as YamlMap)['application/json'] as YamlMap;
    final schema = media['schema'] as YamlMap;
    expect(schema['type'], 'object');
    expect(schema['additionalProperties'], isFalse);
    expect((schema['required'] as YamlList).toList(), ['serial', 'shotId']);
    final properties = schema['properties'] as YamlMap;
    expect(properties.keys.toSet(), {'serial', 'shotId'});
    final serial = properties['serial'] as YamlMap;
    final shotId = properties['shotId'] as YamlMap;
    expect(serial['type'], 'string');
    expect(shotId['type'], 'string');
    expect(serial['pattern'], _serialPattern);
    expect(shotId['pattern'], _shotIdPattern);
    expect(smallRequestBodyTimeout, const Duration(seconds: 10));
  });

  test('every documented response matches the publication contract', () {
    expect(responses.keys.map((key) => '$key').toSet(), {
      '200',
      '400',
      '401',
      '403',
      '404',
      '408',
      '409',
      '412',
      '413',
      '429',
      '500',
      '502',
      '503',
    });
    final okSchema = _jsonSchema(responses['200'] as YamlMap);
    expect(okSchema['type'], 'object');
    expect(okSchema['additionalProperties'], isFalse);
    expect((okSchema['required'] as YamlList).toList(), ['shared', 'url']);
    expect(okSchema['properties'].keys.toSet(), {'shared', 'url'});
    final okProperties = okSchema['properties'] as YamlMap;
    expect((okProperties['shared'] as YamlMap)['enum'], [true]);
    final url = okProperties['url'] as YamlMap;
    expect(url['type'], 'string');
    expect(url['pattern'], _publicUrlPattern);
    expect(url['nullable'], isNot(true));
    expect(
      (responses['200'] as YamlMap)['description'],
      contains('Never null'),
    );
    expect(
      (responses['200'] as YamlMap)['description'],
      contains('outcome_unknown'),
    );
    for (final code in [
      '400',
      '401',
      '404',
      '409',
      '412',
      '429',
      '500',
      '502',
      '503',
    ]) {
      expect(
        _jsonSchema(responses[code] as YamlMap)[r'$ref'],
        '#/components/schemas/ShotPublicationError',
        reason: 'status $code must use the shared publication error schema',
      );
    }
    final forbidden = _jsonSchema(responses['403'] as YamlMap);
    final forbiddenAlternatives = forbidden['oneOf'];
    expect(
      forbiddenAlternatives,
      isA<YamlList>(),
      reason: 'status 403 must document the typed and browser alternatives',
    );
    final alternatives = (forbiddenAlternatives as YamlList).cast<YamlMap>();
    expect(alternatives, hasLength(2));
    final typedForbidden = alternatives.singleWhere(
      (alternative) => alternative[r'$ref'] != null,
    );
    expect(
      typedForbidden[r'$ref'],
      '#/components/schemas/ShotPublicationError',
    );
    final browserForbidden = alternatives.singleWhere(
      (alternative) => alternative[r'$ref'] == null,
    );
    expect(browserForbidden['type'], 'object');
    expect(browserForbidden['additionalProperties'], isFalse);
    expect((browserForbidden['required'] as YamlList).toSet(), {
      'error',
      'remedy',
    });
    final browserProperties = browserForbidden['properties'] as YamlMap;
    expect(browserProperties.keys.toSet(), {'error', 'remedy'});
    expect((browserProperties['error'] as YamlMap)['type'], 'string');
    expect((browserProperties['remedy'] as YamlMap)['type'], 'string');
    final forbiddenDescription = (responses['403'] as YamlMap)['description'];
    expect(forbiddenDescription, contains('not_permitted'));
    expect(forbiddenDescription, contains('denied'));
    expect(forbiddenDescription, contains('remedy'));
    expect(errorSchema['required'], ['error', 'code']);
    final errorProperties = errorSchema['properties'] as YamlMap;
    expect((errorProperties['error'] as YamlMap)['type'], 'string');
    expect((errorProperties['code'] as YamlMap)['type'], 'string');
    expect(
      (errorProperties['code'] as YamlMap)['enum'],
      containsAll([
        'invalid_request',
        'unauthorized',
        'not_permitted',
        'denied',
        'shot_not_found',
        'authorization_changed',
        'account_not_linked',
        'account_auth_invalid',
        'busy',
        'upstream_error',
        'outcome_unknown',
        'confirmation_unavailable',
        'error',
      ]),
    );
    final conflict = (responses['409'] as YamlMap)['description'] as String;
    expect(conflict, contains('authorization_changed'));
    final upstream = (responses['502'] as YamlMap)['description'] as String;
    expect(upstream, contains('upstream_error'));
    expect(upstream, contains('outcome_unknown'));
    expect(upstream, contains('may already be public'));
    expect(upstream, contains('Never retried'));
    for (final (status, example) in [
      (408, 'Request body timed out'),
      (413, 'Request body is too large'),
    ]) {
      final schema = _jsonSchema(responses['$status'] as YamlMap);
      expect(schema['required'], ['error']);
      expect(
        (schema['properties'] as YamlMap)['error'],
        containsPair('example', example),
      );
    }
    expect((responses['408'] as YamlMap)['description'], contains('10-second'));
    expect((responses['413'] as YamlMap)['description'], contains('1,024'));
  });

  test('browser admission refusals are documented and produced', () async {
    final harness = await _SpecHarness.create();
    final info = (spec['info'] as YamlMap)['description'] as String;
    expect(info, contains(crossOriginRequestError));
    expect(info, contains(untrustedBrowserHostError));
    expect(info, contains(unadmittedHostError));

    final forbidden = _jsonSchema(_responseDefinition(operation, '403'));
    final alternatives = (forbidden['oneOf'] as YamlList).cast<YamlMap>();
    final browserAlternative = alternatives.singleWhere(
      (alternative) => alternative[r'$ref'] == null,
    );
    expect((browserAlternative['required'] as YamlList).toSet(), {
      'error',
      'remedy',
    });
    final browserProperties = browserAlternative['properties'] as YamlMap;
    for (final (response, error) in [
      (
        await harness.post(
          headers: {'host': 'localhost:8080', 'origin': 'https://evil.example'},
          context: {_connectionInfoKey: _loopbackPeer},
        ),
        crossOriginRequestError,
      ),
      (
        await harness.post(
          headers: {
            'host': 'evil.example:8080',
            'origin': 'http://localhost:3001',
          },
          context: {_connectionInfoKey: _loopbackPeer},
        ),
        unadmittedHostError,
      ),
      (
        await harness.post(
          headers: {
            'host': '192.168.99.99:8080',
            'origin': 'http://localhost:3001',
          },
          context: {_connectionInfoKey: _loopbackPeer},
        ),
        untrustedBrowserHostError,
      ),
    ]) {
      expect(response.statusCode, 403);
      final body = (jsonDecode(await response.readAsString()) as Map)
          .cast<String, dynamic>();
      expect(body['error'], error);
      expect(body.keys.toSet(), {'error', 'remedy'});
      expect(
        body.keys.toSet(),
        (browserAlternative['required'] as YamlList).toSet(),
      );
      expect(body['error'], isA<String>());
      expect((browserProperties['error'] as YamlMap)['type'], 'string');
      expect(body['remedy'], isA<String>());
      expect(body['remedy'], isNotEmpty);
      expect((browserProperties['remedy'] as YamlMap)['type'], 'string');
      expect(browserAlternative['additionalProperties'], isFalse);
      expect(body.containsKey('code'), isFalse);
    }
    expect(harness.prompts, isEmpty);
    expect(harness.upstream, isEmpty);
  });

  test(
    'authentication refusals match the documented statuses and bodies',
    () async {
      final harness = await _SpecHarness.create();
      await _expectError(
        await harness.post(includeAuth: false),
        spec: spec,
        operation: operation,
        status: 401,
        code: 'unauthorized',
      );
      await _expectError(
        await harness.post(token: 'nope'),
        spec: spec,
        operation: operation,
        status: 401,
        code: 'unauthorized',
      );
      final revoked = harness.tokens.skinToken;
      harness.tokens.rotateSkinToken(_skinCaller);
      await _expectError(
        await harness.post(token: revoked),
        spec: spec,
        operation: operation,
        status: 401,
        code: 'unauthorized',
      );
      for (final token in ['api-token', 'plugin-token']) {
        await _expectError(
          await harness.post(token: token),
          spec: spec,
          operation: operation,
          status: 403,
          code: 'not_permitted',
        );
      }
      expect(harness.prompts, isEmpty);
      expect(harness.upstream, isEmpty);
    },
  );

  test(
    'request shape and identifier constraints match the documented patterns',
    () async {
      final harness = await _SpecHarness.create(linked: false);
      await _expectError(
        await harness.post(),
        spec: spec,
        operation: operation,
        status: 412,
        code: 'account_not_linked',
      );

      for (final body in [
        'not json',
        '[]',
        '{}',
        '{"serial":"DE1-123"}',
        '{"shotId":"1700000000"}',
        '{"serial":"DE1-123","shotId":17}',
        '{"serial":17,"shotId":"1700000000"}',
        '{"serial":null,"shotId":"1700000000"}',
        '{"serial":"DE1-123","shotId":null}',
        '{"serial":"DE1-123","shotId":"1700000000","extra":true}',
      ]) {
        await _expectError(
          await harness.post(body: body),
          spec: spec,
          operation: operation,
          status: 400,
          code: 'invalid_request',
        );
      }

      for (final serial in [
        'A',
        '1',
        'DE1-123',
        'A${'b' * 62}-',
        '-DE1',
        'DE1_123',
        'DE1.123',
        'DE1/123',
        'DE1 123',
        'é',
        'A' * 65,
        '',
      ]) {
        final matches = RegExp(_serialPattern).hasMatch(serial);
        await _expectError(
          await harness.post(
            body: jsonEncode({'serial': serial, 'shotId': '1700000000'}),
          ),
          spec: spec,
          operation: operation,
          status: matches ? 412 : 400,
          code: matches ? 'account_not_linked' : 'invalid_request',
        );
      }

      for (final shotId in [
        '17',
        'a',
        'A0_.:-',
        '.',
        'a.b',
        'A${'0' * 125}.-',
        '..',
        '...',
        'a..b',
        '17&action=unshare',
        '../shot_upload',
        'a b',
        'é',
        '1' * 129,
        '',
      ]) {
        final matches = RegExp(_shotIdPattern).hasMatch(shotId);
        await _expectError(
          await harness.post(
            body: jsonEncode({'serial': 'DE1-123', 'shotId': shotId}),
          ),
          spec: spec,
          operation: operation,
          status: matches ? 412 : 400,
          code: matches ? 'account_not_linked' : 'invalid_request',
        );
      }
      expect(harness.prompts, isEmpty);
      expect(harness.upstream, isEmpty);
    },
  );

  test('malformed request encoding is invalid_request', () async {
    final harness = await _SpecHarness.create(linked: false);
    final response = await harness.handler(
      Request(
        'POST',
        Uri.parse('http://localhost:8080$_path'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer ${harness.tokens.skinToken}',
        },
        body: Stream<List<int>>.fromIterable([
          [0xff, 0xfe, 0x7b],
        ]),
      ),
    );
    await _expectError(
      response,
      spec: spec,
      operation: operation,
      status: 400,
      code: 'invalid_request',
    );
  });

  test('body limits use the shared 408 and 413 responses', () async {
    final harness = await _SpecHarness.create();
    final accepted = _paddedBody(1024);
    expect(utf8.encode(accepted).length, 1024);
    await _expectPublished(
      await harness.post(body: accepted),
      operation: operation,
      expectedUrl: _validUrl,
    );
    await _expectSharedBodyError(
      await harness.post(body: _paddedBody(1025)),
      operation: operation,
      status: 413,
    );
    final chunked = await harness.handler(
      Request(
        'POST',
        Uri.parse('http://localhost:8080$_path'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer ${harness.tokens.skinToken}',
        },
        body: Stream<List<int>>.fromIterable([
          utf8.encode(_paddedBody(600)),
          utf8.encode(_paddedBody(1025).substring(600)),
        ]),
      ),
    );
    await _expectSharedBodyError(chunked, operation: operation, status: 413);
    expect(harness.upstream, hasLength(1));
    expect(harness.prompts, hasLength(1));

    final timeoutHarness = await _SpecHarness.create();
    final timeoutCompleter = Completer<Response>();
    fakeAsync((async) {
      final controller = StreamController<List<int>>();
      Future.sync(
        () => timeoutHarness.handler(
          Request(
            'POST',
            Uri.parse('http://localhost:8080$_path'),
            headers: {
              'content-type': 'application/json',
              'authorization': 'Bearer ${timeoutHarness.tokens.skinToken}',
            },
            body: controller.stream,
          ),
        ),
      ).then(
        timeoutCompleter.complete,
        onError: timeoutCompleter.completeError,
      );
      async.flushMicrotasks();
      expect(timeoutCompleter.isCompleted, isFalse);
      async.elapse(const Duration(seconds: 9));
      async.flushMicrotasks();
      expect(timeoutCompleter.isCompleted, isFalse);
      async.elapse(const Duration(seconds: 1));
      async.flushMicrotasks();
      unawaited(controller.close());
    });
    await _expectSharedBodyError(
      await timeoutCompleter.future,
      operation: operation,
      status: 408,
    );
    expect(timeoutHarness.upstream, isEmpty);
    expect(timeoutHarness.prompts, isEmpty);
  });

  test(
    'every reachable handler outcome matches its documented schema',
    () async {
      final harness = await _SpecHarness.create();
      await _expectPublished(
        await harness.post(),
        operation: operation,
        expectedUrl: _validUrl,
      );
      expect(harness.upstream, hasLength(1));
      expect(harness.prompts, hasLength(1));
      await _expectError(
        await harness.post(body: '{}'),
        spec: spec,
        operation: operation,
        status: 400,
        code: 'invalid_request',
      );
      harness.answer = () async => ShotPublicationChoice.deny;
      await _expectError(
        await harness.post(),
        spec: spec,
        operation: operation,
        status: 403,
        code: 'denied',
      );

      final missingShot = await _SpecHarness.create();
      missingShot.respond = (_) async => http.Response('not found', 404);
      await _expectError(
        await missingShot.post(),
        spec: spec,
        operation: operation,
        status: 404,
        code: 'shot_not_found',
      );

      final invalidAuth = await _SpecHarness.create();
      invalidAuth.respond = (_) async => http.Response('unauthorized', 401);
      await _expectError(
        await invalidAuth.post(),
        spec: spec,
        operation: operation,
        status: 412,
        code: 'account_auth_invalid',
      );

      final unavailable = await _SpecHarness.create();
      unavailable.answer = () async =>
          throw ShotPublicationUnavailableException();
      await _expectError(
        await unavailable.post(),
        spec: spec,
        operation: operation,
        status: 503,
        code: 'confirmation_unavailable',
      );

      final failed = await _SpecHarness.create();
      failed.answer = () async => throw StateError('boom');
      await _expectError(
        await failed.post(),
        spec: spec,
        operation: operation,
        status: 500,
        code: 'error',
      );

      final upstreamError = await _SpecHarness.create();
      upstreamError.respond = (_) async => http.Response('nope', 500);
      await _expectError(
        await upstreamError.post(),
        spec: spec,
        operation: operation,
        status: 502,
        code: 'upstream_error',
        upstreamStatus: 500,
      );
      expect(upstreamError.upstream, hasLength(1));

      final unknown = await _SpecHarness.create();
      unknown.respond = (_) async => http.Response('{"ok":true}', 200);
      final uncertain = await _expectError(
        await unknown.post(),
        spec: spec,
        operation: operation,
        status: 502,
        code: 'outcome_unknown',
      );
      expect(uncertain['error'], contains('may already be public'));
      expect(unknown.upstream, hasLength(1));
      expect(unknown.prompts, hasLength(1));
    },
  );

  test('pending confirmation and token rotation produce 429 and 409', () async {
    final busy = await _SpecHarness.create();
    final promptStarted = Completer<void>();
    final release = Completer<ShotPublicationChoice?>();
    busy.answer = () {
      promptStarted.complete();
      return release.future;
    };
    final first = busy.post();
    await promptStarted.future;
    await _expectError(
      await busy.post(),
      spec: spec,
      operation: operation,
      status: 429,
      code: 'busy',
    );
    release.complete(ShotPublicationChoice.publishOnce);
    await _expectPublished(await first, operation: operation);

    final changed = await _SpecHarness.create();
    final changedStarted = Completer<void>();
    final changedRelease = Completer<ShotPublicationChoice?>();
    changed.answer = () {
      changedStarted.complete();
      return changedRelease.future;
    };
    final oldToken = changed.tokens.skinToken;
    final pending = changed.post(token: oldToken);
    await changedStarted.future;
    changed.tokens.rotateSkinToken(_skinCaller);
    changedRelease.complete(ShotPublicationChoice.publishOnce);
    await _expectError(
      await pending,
      spec: spec,
      operation: operation,
      status: 409,
      code: 'authorization_changed',
    );
    expect(changed.upstream, isEmpty);
  });
}
