import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/services/release_request.dart';

final versionedUserAgent = 'Decaid/${BuildInfo.version}';

const mirrorReleaseUrl =
    'https://fast.decentespresso.com/decentespresso/decaid/releases/download/'
    'v1.0.0/app.apk';
const githubReleaseUrl =
    'https://github.com/decentespresso/decaid/releases/download/v1.0.0/app.apk';
const assetReleaseUrl =
    'https://release-assets.githubusercontent.com/github-production-release-'
    'asset/app.apk';

const syntheticAccountHeaders = {
  'Authorization': 'Bearer ghp-synthetic-account-token',
  'Cookie': 'session=synthetic-account-session',
  'Proxy-Authorization': 'Basic c3ludGhldGljOmFjY291bnQ=',
};

const credentialHeaderNames = {
  'authorization',
  'cookie',
  'proxy-authorization',
};

void expectVersionedUserAgent(Iterable<http.BaseRequest> requests) {
  expect(requests, isNotEmpty);
  expect(
    requests.map((request) => request.headers['user-agent']),
    everyElement(versionedUserAgent),
  );
}

void expectNoCredentialHeaders(Iterable<http.BaseRequest> requests) {
  expect(requests, isNotEmpty);
  for (final request in requests) {
    expect(
      request.headers.keys.map((key) => key.toLowerCase()),
      everyElement(isNot(isIn(credentialHeaderNames))),
    );
  }
}

class _SeenRequest {
  _SeenRequest(HttpRequest request)
    : method = request.method,
      path = request.uri.path,
      userAgent = request.headers.value(HttpHeaders.userAgentHeader),
      authorization = request.headers.value(HttpHeaders.authorizationHeader),
      cookie = request.headers.value(HttpHeaders.cookieHeader),
      proxyAuthorization = request.headers.value(
        HttpHeaders.proxyAuthorizationHeader,
      );

  final String method;
  final String path;
  final String? userAgent;
  final String? authorization;
  final String? cookie;
  final String? proxyAuthorization;
}

class _TestServer {
  _TestServer._(this._server);

  final HttpServer _server;
  final seen = <_SeenRequest>[];

  String get origin => 'http://${_server.address.address}:${_server.port}';

  static Future<_TestServer> start(
    Future<void> Function(HttpRequest request, String origin) handler,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final instance = _TestServer._(server);
    server.listen((request) {
      instance.seen.add(_SeenRequest(request));
      handler(request, instance.origin);
    });
    return instance;
  }

  Future<void> close() => _server.close(force: true);
}

void main() {
  group('releaseUserAgent', () {
    test('derives the value from the build version', () {
      expect(releaseUserAgent(), versionedUserAgent);
      expect(releaseUserAgent(), isNot('Decaid'));
      expect(releaseUserAgent(), startsWith('Decaid/'));
    });

    for (final (version, expected) in <(String, String)>[
      ('0.9.4', 'Decaid/0.9.4'),
      ('0.9.4-beta.1', 'Decaid/0.9.4-beta.1'),
      (' 1.2.3 ', 'Decaid/1.2.3'),
      ('', 'Decaid/unknown'),
    ]) {
      test('formats "$version" as $expected', () {
        expect(releaseUserAgent(version: version), expected);
      });
    }

    test(
      'headers always keep the versioned user agent and drop credentials',
      () {
        expect(releaseRequestHeaders()['User-Agent'], versionedUserAgent);
        expect(
          releaseRequestHeaders(headers: {'User-Agent': 'other'})['User-Agent'],
          versionedUserAgent,
        );
        expect(
          releaseRequestHeaders(headers: {'user-agent': 'other'})['User-Agent'],
          versionedUserAgent,
        );
        final withCredentials = releaseRequestHeaders(
          headers: {
            'Authorization': 'Bearer secret',
            'cookie': 'session=secret',
            'If-None-Match': '"v1"',
          },
        );
        expect(withCredentials['User-Agent'], versionedUserAgent);
        expect(withCredentials['If-None-Match'], '"v1"');
        expect(
          withCredentials.keys.map((key) => key.toLowerCase()),
          everyElement(isNot(anyOf('authorization', 'cookie'))),
        );
      },
    );
  });

  group('bounded lifecycle', () {
    test(
      'raw redirect rejection precedes parsing and cancels response',
      () async {
        var sends = 0;
        var cancelled = false;
        const location = 'https://[malformed/../asset';
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        final client = MockClient.streaming((_, _) async {
          sends++;
          return http.StreamedResponse(
            body.stream,
            302,
            headers: {'location': location},
          );
        });
        await expectLater(
          releaseStreamRequest(
            client,
            Uri.parse(mirrorReleaseUrl),
            cancelResponseBodyOnRejection: true,
            rawRedirectValidator: (raw) {
              expect(raw, location);
              return false;
            },
          ),
          throwsA(isA<ReleaseRedirectRejectedException>()),
        );
        expect(sends, 1);
        expect(cancelled, isTrue);
      },
    );

    test('malformed Location cancels an open body with bounded cleanup and the legacy exception for the default shared caller', () async {
      var sends = 0;
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          cancelled = true;
          return Completer<void>().future;
        },
      );
      addTearDown(() {
        if (!body.isClosed) unawaited(body.close());
      });
      final client = MockClient.streaming((_, _) async {
        sends++;
        return http.StreamedResponse(
          body.stream,
          302,
          headers: {'location': 'https://['},
        );
      });

      final error =
          await releaseStreamRequest(client, Uri.parse(mirrorReleaseUrl))
              .then<Object?>((_) => null, onError: (Object error) => error)
              .timeout(const Duration(seconds: 2));

      expect(error, isA<FormatException>());
      expect(error, isNot(isA<ReleaseRedirectRejectedException>()));
      expect(sends, 1);
      expect(cancelled, isTrue);
    });

    for (final validateRaw in [false, true]) {
      test(
        'raw redirect validation opt-in $validateRaw preserves direct resolution',
        () async {
          final requests = <Uri>[];
          final rawLocations = <String>[];
          const location = 'v1.0.0/../app.apk?signature=valid%2Fvalue';
          final client = MockClient.streaming((request, _) async {
            requests.add(request.url);
            if (requests.length == 1) {
              return http.StreamedResponse(
                const Stream.empty(),
                302,
                headers: {'location': location},
              );
            }
            return http.StreamedResponse(Stream.value([1]), 200);
          });
          final response = await releaseStreamRequest(
            client,
            Uri.parse(mirrorReleaseUrl),
            rawRedirectValidator: validateRaw
                ? (raw) {
                    rawLocations.add(raw);
                    return true;
                  }
                : null,
          );
          expect(await response.stream.toBytes(), [1]);
          expect(requests, [
            Uri.parse(mirrorReleaseUrl),
            Uri.parse(mirrorReleaseUrl).resolve(location),
          ]);
          expect(rawLocations, validateRaw ? [location] : isEmpty);
        },
      );
    }

    test('late headers after request timeout cancel body without redirect', () {
      fakeAsync((time) {
        final pending = Completer<http.StreamedResponse>();
        var cancelled = false;
        var sends = 0;
        Object? failure;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        final client = MockClient.streaming((request, _) {
          sends++;
          return pending.future;
        });
        releaseStreamRequest(
          client,
          Uri.parse(mirrorReleaseUrl),
          requestTimeout: const Duration(seconds: 5),
          totalTimeout: const Duration(seconds: 10),
          cancelResponseBodyOnRejection: true,
        ).then<void>(
          (_) => fail('headers must time out'),
          onError: (Object e) {
            failure = e;
          },
        );
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 5));
        expect(failure, isA<TimeoutException>());
        pending.complete(
          http.StreamedResponse(
            body.stream,
            302,
            headers: {'location': githubReleaseUrl},
          ),
        );
        time.flushMicrotasks();
        expect(cancelled, isTrue, reason: 'late response must be cancelled');
        expect(sends, 1);
        time.elapse(const Duration(minutes: 1));
        expect(sends, 1);
      });
    });

    test('strict mirror exact GitHub CDN chain strips synthetic account headers on every hop', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        if (request.url.toString() == mirrorReleaseUrl) {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': githubReleaseUrl},
          );
        }
        if (request.url.toString() == githubReleaseUrl) {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': assetReleaseUrl},
          );
        }
        return http.StreamedResponse(Stream.value([1, 2, 3]), 200);
      });
      final response = await releaseStreamRequest(
        client,
        Uri.parse(mirrorReleaseUrl),
        headers: syntheticAccountHeaders,
        totalTimeout: const Duration(seconds: 60),
        maxResponseBodyBytes: 3,
        cancelResponseBodyOnRejection: true,
        redirectValidator: (current, next) =>
            (current.toString() == mirrorReleaseUrl &&
                next.toString() == githubReleaseUrl) ||
            (current.toString() == githubReleaseUrl &&
                next.toString() == assetReleaseUrl),
      );
      expect(await response.stream.toBytes(), [1, 2, 3]);
      expect(requests, hasLength(3));
      expectNoCredentialHeaders(requests);
      expectVersionedUserAgent(requests);
    });

    test('strict header size rejection cancels never ending body within cleanup bound', () {
      fakeAsync((time) {
        var cancelled = false;
        Object? failure;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
            return Completer<void>().future;
          },
        );
        releaseStreamRequest(
          MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              body.stream,
              200,
              headers: {'oversized': 'header-value'},
            ),
          ),
          Uri.parse(mirrorReleaseUrl),
          maxResponseHeaderBytes: 1,
          totalTimeout: const Duration(seconds: 10),
          cancelResponseBodyOnRejection: true,
        ).then<void>(
          (_) => fail('headers must be rejected'),
          onError: (Object error) {
            failure = error;
          },
        );
        time.flushMicrotasks();
        time.elapse(const Duration(milliseconds: 100));
        expect(cancelled, isTrue);
        expect(failure, isA<http.ClientException>());
      });
    });

    test(
      'strict unknown-length body rejects streamed bytes exceeding size',
      () {
        fakeAsync((time) {
          var cancelled = false;
          Object? failure;
          final body = StreamController<List<int>>(
            onCancel: () {
              cancelled = true;
            },
          );
          releaseStreamRequest(
                MockClient.streaming(
                  (_, _) async => http.StreamedResponse(body.stream, 200),
                ),
                Uri.parse(mirrorReleaseUrl),
                maxResponseBodyBytes: 3,
              )
              .then((response) => response.stream.toBytes())
              .then<void>(
                (_) => fail('oversized bytes must be rejected'),
                onError: (Object error) {
                  failure = error;
                },
              );
          time.flushMicrotasks();
          body.add([1, 2, 3, 4]);
          time.flushMicrotasks();
          expect(failure, isA<ReleaseResponseSizeException>());
          expect(cancelled, isTrue);
        });
      },
    );

    test(
      'advertised size cap applies to a terminal redirect and cancels its body',
      () async {
        var cancelled = false;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        final requests = <Uri>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request.url);
          return http.StreamedResponse(
            body.stream,
            302,
            headers: {'location': '/next'},
            contentLength: 4,
          );
        });

        await expectLater(
          releaseStreamRequest(
            client,
            Uri.parse(mirrorReleaseUrl),
            maxRedirects: 0,
            maxResponseBodyBytes: 3,
            cancelResponseBodyOnRejection: true,
          ),
          throwsA(isA<ReleaseResponseSizeException>()),
        );
        expect(cancelled, isTrue);
        expect(requests, [Uri.parse(mirrorReleaseUrl)]);
      },
    );

    test(
      'advertised size cap applies when redirect rejection is not cancellable',
      () async {
        final requests = <Uri>[];
        final client = MockClient.streaming((request, _) async {
          requests.add(request.url);
          return http.StreamedResponse(
            Stream.value([1, 2, 3, 4]),
            302,
            headers: {'location': '/next'},
            contentLength: 4,
          );
        });

        await expectLater(
          releaseStreamRequest(
            client,
            Uri.parse(mirrorReleaseUrl),
            maxResponseBodyBytes: 3,
            cancelResponseBodyOnRejection: false,
          ),
          throwsA(isA<ReleaseResponseSizeException>()),
        );
        expect(requests, [Uri.parse(mirrorReleaseUrl)]);
      },
    );

    test('body idle timeout bounds a stalled body without empty chunks resetting it', () {
      fakeAsync((time) {
        var cancelled = false;
        Object? failure;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        addTearDown(() {
          if (!body.isClosed) unawaited(body.close());
        });
        releaseStreamRequest(
              MockClient.streaming(
                (_, _) async => http.StreamedResponse(body.stream, 200),
              ),
              Uri.parse(mirrorReleaseUrl),
              bodyIdleTimeout: const Duration(seconds: 5),
            )
            .then((response) => response.stream.toBytes())
            .then<void>(
              (_) => fail('stalled body must time out'),
              onError: (Object error) {
                failure = error;
              },
            );
        time.flushMicrotasks();
        body.add([1]);
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 4));
        body.add(const []);
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 1));
        time.flushMicrotasks();
        expect(failure, isA<TimeoutException>());
        expect(cancelled, isTrue);
      });
    });

    test('late send error after header timeout remains handled', () {
      fakeAsync((time) {
        final pending = Completer<http.StreamedResponse>();
        Object? failure;
        releaseStreamRequest(
          MockClient.streaming((_, _) => pending.future),
          Uri.parse(mirrorReleaseUrl),
          requestTimeout: const Duration(seconds: 5),
        ).then<void>(
          (_) => fail('headers must time out'),
          onError: (Object error) {
            failure = error;
          },
        );
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 5));
        expect(failure, isA<TimeoutException>());
        pending.completeError(StateError('late network failure'));
        time.flushMicrotasks();
      });
    });

    test('total deadline spans redirect headers under fake time', () {
      fakeAsync((time) {
        var sends = 0;
        var cancelled = 0;
        Object? failure;
        final pending = <Completer<http.StreamedResponse>>[];
        final client = MockClient.streaming((request, _) {
          sends++;
          final response = Completer<http.StreamedResponse>();
          pending.add(response);
          return response.future;
        });
        releaseStreamRequest(
          client,
          Uri.parse(mirrorReleaseUrl),
          requestTimeout: const Duration(seconds: 9),
          totalTimeout: const Duration(seconds: 10),
          cancelResponseBodyOnRejection: true,
        ).then<void>(
          (_) => fail('redirect chain must time out'),
          onError: (Object e) {
            failure = e;
          },
        );
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 6));
        pending.first.complete(
          http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': githubReleaseUrl},
          ),
        );
        time.flushMicrotasks();
        expect(sends, 2);
        time.elapse(const Duration(seconds: 4));
        expect(
          failure,
          isA<TimeoutException>(),
          reason: 'total deadline is not per hop',
        );
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled++;
          },
        );
        pending.last.complete(
          http.StreamedResponse(
            body.stream,
            302,
            headers: {'location': assetReleaseUrl},
          ),
        );
        time.flushMicrotasks();
        expect(cancelled, 1);
        expect(sends, 2);
      });
    });

    test('total deadline includes slow drip body after delayed headers', () {
      fakeAsync((time) {
        final pending = Completer<http.StreamedResponse>();
        var cancelled = false;
        Object? failure;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        releaseStreamRequest(
              MockClient.streaming((_, _) => pending.future),
              Uri.parse(mirrorReleaseUrl),
              totalTimeout: const Duration(seconds: 10),
            )
            .then((response) => response.stream.toBytes())
            .then<void>(
              (_) => fail('slow body must time out'),
              onError: (Object e) {
                failure = e;
              },
            );
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 6));
        pending.complete(http.StreamedResponse(body.stream, 200));
        time.flushMicrotasks();
        for (var i = 0; i < 4; i++) {
          body.add([1]);
          time.flushMicrotasks();
          time.elapse(const Duration(seconds: 1));
        }
        expect(failure, isA<TimeoutException>());
        expect(cancelled, isTrue);
      });
    });

    test('redirect cancellation cannot extend operation deadline', () {
      fakeAsync((time) {
        var sends = 0;
        Object? failure;
        final never = Completer<void>();
        final body = StreamController<List<int>>(onCancel: () => never.future);
        releaseStreamRequest(
          MockClient.streaming((_, _) async {
            sends++;
            return http.StreamedResponse(
              body.stream,
              302,
              headers: {'location': githubReleaseUrl},
            );
          }),
          Uri.parse(mirrorReleaseUrl),
          totalTimeout: const Duration(milliseconds: 50),
          cancelResponseBodyOnRejection: true,
        ).then<void>(
          (_) => fail('must time out'),
          onError: (Object e) {
            failure = e;
          },
        );
        time.flushMicrotasks();
        time.elapse(const Duration(milliseconds: 50));
        expect(failure, isA<TimeoutException>());
        expect(sends, 1);
      });
    });
  });

  group('request shaping', () {
    test(
      'buffered GET sends the versioned user agent without auto redirects',
      () async {
        final requests = <http.Request>[];
        final response = await releaseGet(
          'https://fast.decentespresso.com/channels.json',
          client: MockClient((request) async {
            requests.add(request);
            return http.Response('{"stable":"v1"}', 200);
          }),
        );

        expect(response.body, '{"stable":"v1"}');
        expect(requests.single.headers['user-agent'], versionedUserAgent);
        expect(requests.single.followRedirects, isFalse);
        expect(requests.single.headers.containsKey('authorization'), isFalse);
      },
    );

    test('HEAD channel pointer checks send the versioned user agent', () async {
      final requests = <http.Request>[];
      final response = await releaseHead(
        'https://fast.decentespresso.com/channel/stable',
        client: MockClient((request) async {
          requests.add(request);
          return http.Response('', 200, headers: {'etag': '"channel-1"'});
        }),
      );

      expect(response.statusCode, 200);
      expect(response.headers['etag'], '"channel-1"');
      expect(requests.single.method, 'HEAD');
      expect(requests.single.headers['user-agent'], versionedUserAgent);
      expect(requests.single.followRedirects, isFalse);
    });

    test('streamed requests send the versioned user agent', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        return http.StreamedResponse(
          Stream.fromIterable([
            [1, 2, 3],
          ]),
          200,
          contentLength: 3,
        );
      });

      final response = await releaseStreamRequest(
        client,
        Uri.parse('https://fast.decentespresso.com/app.apk'),
      );

      expect(await response.stream.toBytes(), [1, 2, 3]);
      expect(requests.single.headers['user-agent'], versionedUserAgent);
      expect(requests.single.followRedirects, isFalse);
    });

    test(
      'redirect hops rebuild headers and resolve relative locations',
      () async {
        final requests = <http.Request>[];
        final response = await releaseGet(
          'https://fast.decentespresso.com/mirror/skin.zip',
          client: MockClient((request) async {
            requests.add(request);
            if (request.url.path == '/mirror/skin.zip') {
              return http.Response(
                '',
                302,
                headers: {'location': '/artifacts/skin.zip'},
              );
            }
            return http.Response.bytes([4, 5, 6], 200);
          }),
        );

        expect(response.bodyBytes, [4, 5, 6]);
        expect(requests.map((request) => request.url.toString()), [
          'https://fast.decentespresso.com/mirror/skin.zip',
          'https://fast.decentespresso.com/artifacts/skin.zip',
        ]);
        expect(
          requests.map((request) => request.headers['user-agent']),
          everyElement(versionedUserAgent),
        );
        expect(
          requests.map((request) => request.followRedirects),
          everyElement(isFalse),
        );
      },
    );

    test(
      'redirect chains stop at the limit and return the last response',
      () async {
        var requests = 0;
        final response = await releaseGet(
          'https://fast.decentespresso.com/loop',
          client: MockClient((_) async {
            requests++;
            return http.Response('', 302, headers: {'location': '/loop'});
          }),
        );

        expect(response.statusCode, 302);
        expect(requests, releaseRedirectLimit + 1);
      },
    );

    test('a zero limit returns the channel pointer itself', () async {
      var requests = 0;
      final response = await releaseGet(
        'https://fast.decentespresso.com/channel/stable',
        client: MockClient((_) async {
          requests++;
          return http.Response(
            '',
            307,
            headers: {'location': '/artifacts/app.apk'},
          );
        }),
        maxRedirects: 0,
      );

      expect(response.statusCode, 307);
      expect(response.headers['location'], '/artifacts/app.apk');
      expect(requests, 1);
    });

    test('non-http redirect targets are not followed', () async {
      var requests = 0;
      final response = await releaseGet(
        'https://fast.decentespresso.com/mirror.apk',
        client: MockClient((_) async {
          requests++;
          return http.Response(
            '',
            302,
            headers: {'location': 'file:///etc/passwd'},
          );
        }),
      );

      expect(response.statusCode, 302);
      expect(requests, 1);
    });
  });

  group('named host chains', () {
    for (final status in [302, 307]) {
      test(
        'a $status mirror to github to assets chain carries no credentials',
        () async {
          final requests = <http.Request>[];
          final response = await releaseGet(
            mirrorReleaseUrl,
            headers: syntheticAccountHeaders,
            client: MockClient((request) async {
              requests.add(request);
              return switch (request.url.toString()) {
                mirrorReleaseUrl => http.Response(
                  '',
                  status,
                  headers: {'location': githubReleaseUrl},
                ),
                githubReleaseUrl => http.Response(
                  '',
                  status,
                  headers: {'location': assetReleaseUrl},
                ),
                assetReleaseUrl => http.Response.bytes([10, 11, 12], 200),
                _ => http.Response('', 404),
              };
            }),
          );

          expect(response.statusCode, 200);
          expect(response.bodyBytes, [10, 11, 12]);
          expect(requests.map((request) => request.url.toString()), [
            mirrorReleaseUrl,
            githubReleaseUrl,
            assetReleaseUrl,
          ]);
          expect(requests.map((request) => request.url.host), [
            'fast.decentespresso.com',
            'github.com',
            'release-assets.githubusercontent.com',
          ]);
          expect(
            requests.map((request) => request.method),
            everyElement('GET'),
          );
          expect(
            requests.map((request) => request.followRedirects),
            everyElement(isFalse),
          );
          expectVersionedUserAgent(requests);
          expectNoCredentialHeaders(requests);
        },
      );
    }

    test('a github to assets hop keeps the versioned user agent', () async {
      final requests = <http.Request>[];
      final response = await releaseHead(
        githubReleaseUrl,
        headers: syntheticAccountHeaders,
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.host == 'github.com') {
            return http.Response(
              '',
              302,
              headers: {'location': assetReleaseUrl},
            );
          }
          return http.Response('', 200, headers: {'etag': '"asset-1"'});
        }),
      );

      expect(response.statusCode, 200);
      expect(response.headers['etag'], '"asset-1"');
      expect(requests.map((request) => request.url.toString()), [
        githubReleaseUrl,
        assetReleaseUrl,
      ]);
      expect(requests.map((request) => request.method), everyElement('HEAD'));
      expectVersionedUserAgent(requests);
      expectNoCredentialHeaders(requests);
    });

    test(
      'a caller fallback from an unavailable mirror requests github.com',
      () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          if (request.url.host == 'fast.decentespresso.com') {
            return http.Response('', 503);
          }
          return http.Response.bytes([13, 14, 15], 200);
        });

        Future<http.Response> mirrorThenGithub(
          String mirror,
          String direct,
        ) async {
          final mirrored = await releaseGet(
            mirror,
            client: client,
            headers: syntheticAccountHeaders,
          );
          if (mirrored.statusCode == 200) return mirrored;
          return releaseGet(
            direct,
            client: client,
            headers: syntheticAccountHeaders,
          );
        }

        final response = await mirrorThenGithub(
          mirrorReleaseUrl,
          githubReleaseUrl,
        );

        expect(response.statusCode, 200);
        expect(response.bodyBytes, [13, 14, 15]);
        expect(requests.map((request) => request.url.toString()), [
          mirrorReleaseUrl,
          githubReleaseUrl,
        ]);
        expect(requests.map((request) => request.url.host), [
          'fast.decentespresso.com',
          'github.com',
        ]);
        expectVersionedUserAgent(requests);
        expectNoCredentialHeaders(requests);
      },
    );
  });

  group('redirect downgrade', () {
    test('rejects an https to http redirect before the next request', () async {
      final requests = <http.BaseRequest>[];
      var drained = 0;
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        if (request.url.path == '/channels.json') {
          return http.StreamedResponse(
            Stream.fromIterable([
              [1],
            ]),
            200,
            contentLength: 1,
          );
        }
        return http.StreamedResponse(
          Stream.fromIterable([
            [1, 2, 3],
            [4, 5],
          ]).map((chunk) {
            drained += chunk.length;
            return chunk;
          }),
          302,
          headers: {
            'location': 'http://fast.decentespresso.com/artifacts/app.apk',
          },
        );
      });

      await expectLater(
        releaseStreamRequest(client, Uri.parse(mirrorReleaseUrl)),
        throwsA(isA<http.ClientException>()),
      );

      expect(requests, hasLength(1));
      expect(requests.single.url.toString(), mirrorReleaseUrl);
      expect(requests.single.headers['user-agent'], versionedUserAgent);
      expect(
        requests.map((request) => request.url.scheme),
        everyElement('https'),
      );
      expect(drained, 5);

      final later = await releaseGet(
        'https://fast.decentespresso.com/channels.json',
        client: client,
      );

      expect(later.statusCode, 200);
      expect(later.bodyBytes, [1]);
      expect(requests, hasLength(2));
    });

    test('rejects a downgrade after following a secure hop', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, body) async {
        requests.add(request);
        return http.StreamedResponse(
          const Stream.empty(),
          request.url.host == 'fast.decentespresso.com' ? 307 : 308,
          headers: {
            'location': request.url.host == 'fast.decentespresso.com'
                ? githubReleaseUrl
                : 'http://github.com/decentespresso/decaid/app.apk',
          },
        );
      });

      await expectLater(
        releaseStreamRequest(client, Uri.parse(mirrorReleaseUrl)),
        throwsA(isA<http.ClientException>()),
      );

      expect(requests.map((request) => request.url.scheme), ['https', 'https']);
      expectVersionedUserAgent(requests);
      expectNoCredentialHeaders(requests);
    });

    test('follows an http loopback redirect', () async {
      final server = await _TestServer.start((request, origin) async {
        if (request.uri.path == '/mirror/app.apk') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '$origin/artifacts/app.apk',
          );
        } else {
          request.response.add([3, 2, 1]);
        }
        await request.response.close();
      });
      addTearDown(server.close);

      final response = await releaseGet('${server.origin}/mirror/app.apk');

      expect(response.statusCode, 200);
      expect(response.bodyBytes, [3, 2, 1]);
      expect(server.seen.map((request) => request.path), [
        '/mirror/app.apk',
        '/artifacts/app.apk',
      ]);
      expect(
        server.seen.map((request) => request.userAgent),
        everyElement(versionedUserAgent),
      );
    });
  });

  group('cross-origin redirects', () {
    for (final status in [302, 307]) {
      test('a $status redirect to another origin drops credentials', () async {
        final destination = await _TestServer.start((request, origin) async {
          request.response.add([7, 8, 9]);
          await request.response.close();
        });
        addTearDown(destination.close);
        final mirror = await _TestServer.start((request, origin) async {
          request.response.statusCode = status;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '${destination.origin}/artifacts/app.apk',
          );
          await request.response.close();
        });
        addTearDown(mirror.close);

        final response = await releaseGet(
          '${mirror.origin}/mirror/app.apk',
          headers: {
            'Authorization': 'Bearer ghp-synthetic-pat',
            'Cookie': 'session=synthetic-account',
            'Proxy-Authorization': 'Basic c3ludGhldGljOmFjY291bnQ=',
          },
        );

        expect(response.statusCode, 200);
        expect(response.bodyBytes, [7, 8, 9]);
        expect(mirror.origin, isNot(destination.origin));
        expect(mirror.seen.single.path, '/mirror/app.apk');
        expect(destination.seen.single.path, '/artifacts/app.apk');
        for (final seen in [...mirror.seen, ...destination.seen]) {
          expect(seen.userAgent, versionedUserAgent);
          expect(seen.authorization, isNull);
          expect(seen.cookie, isNull);
          expect(seen.proxyAuthorization, isNull);
        }
      });
    }
  });

  group('bounded reads', () {
    final bounds = ReleaseResponseLimits(
      maxBytes: 4096,
      timeout: Duration(milliseconds: 100),
    );

    test('refuses an asset redirect to a non-default HTTPS port', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        return http.StreamedResponse(
          Stream.value(const []),
          302,
          headers: {
            'location':
                'https://github.com:8443/decentespresso/decaid/releases/'
                'download/v1.0.0/app.apk',
          },
        );
      });

      await expectLater(
        releaseBoundedGet(
          client,
          Uri.parse(githubReleaseUrl),
          allowedHosts: const {'github.com'},
          limits: bounds,
        ),
        throwsA(isA<http.ClientException>()),
      );
      expect(requests, hasLength(1));
    });

    test(
      'normalizes an unparsable asset redirect into a transport error',
      () async {
        final requests = <http.BaseRequest>[];
        var cancelled = false;
        final client = MockClient.streaming((request, _) async {
          requests.add(request);
          final body = StreamController<List<int>>(
            onCancel: () => cancelled = true,
          );
          return http.StreamedResponse(
            body.stream,
            302,
            headers: {'location': 'https://['},
          );
        });

        await expectLater(
          releaseBoundedGet(
            client,
            Uri.parse(githubReleaseUrl),
            allowedHosts: const {'github.com'},
            limits: bounds,
          ),
          throwsA(
            isA<http.ClientException>().having(
              (error) => error.message,
              'message',
              isNot(contains('https://[')),
            ),
          ),
        );
        expect(requests, hasLength(1));
        expect(cancelled, isTrue);
        expectNoCredentialHeaders(requests);
      },
    );

    test('aborts an in-flight body read when the caller cancels', () async {
      final requests = <http.BaseRequest>[];
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      final client = MockClient.streaming((request, _) async {
        requests.add(request);
        return http.StreamedResponse(body.stream, 200, contentLength: 8);
      });
      final cancel = Completer<void>();
      final stopwatch = Stopwatch()..start();

      final pending = releaseBoundedGet(
        client,
        Uri.parse(githubReleaseUrl),
        allowedHosts: const {'github.com'},
        limits: ReleaseResponseLimits(
          maxBytes: 4096,
          timeout: const Duration(seconds: 20),
        ),
        abortTrigger: cancel.future,
      );
      final expectation = expectLater(
        pending,
        throwsA(
          isA<ReleaseResponseBoundsException>().having(
            (error) => error.reason,
            'reason',
            ReleaseResponseBound.timedOut,
          ),
        ),
      );
      for (var attempt = 0; attempt < 200 && requests.isEmpty; attempt++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(requests, hasLength(1));

      cancel.complete();
      await expectation;

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
      expectNoCredentialHeaders(requests);
    });

    test('aborts a stalled header read when the caller cancels', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) {
        requests.add(request);
        return Completer<http.StreamedResponse>().future;
      });
      final cancel = Completer<void>();
      final stopwatch = Stopwatch()..start();

      final pending = releaseBoundedGet(
        client,
        Uri.parse(githubReleaseUrl),
        allowedHosts: const {'github.com'},
        limits: ReleaseResponseLimits(
          maxBytes: 4096,
          timeout: const Duration(seconds: 20),
        ),
        abortTrigger: cancel.future,
      );
      final expectation = expectLater(
        pending,
        throwsA(
          isA<ReleaseResponseBoundsException>().having(
            (error) => error.reason,
            'reason',
            ReleaseResponseBound.timedOut,
          ),
        ),
      );
      for (var attempt = 0; attempt < 200 && requests.isEmpty; attempt++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(requests, hasLength(1));

      cancel.complete();
      await expectation.timeout(const Duration(seconds: 2));

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(requests, hasLength(1));
      expectNoCredentialHeaders(requests);
    });

    test('returns when headers never arrive', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient.streaming((request, _) {
        requests.add(request);
        return Completer<http.StreamedResponse>().future;
      });
      final stopwatch = Stopwatch()..start();

      await expectLater(
        releaseBoundedGet(
          client,
          Uri.parse(githubReleaseUrl),
          allowedHosts: const {'github.com'},
          limits: bounds,
        ).timeout(const Duration(seconds: 2)),
        throwsA(
          isA<ReleaseResponseBoundsException>().having(
            (error) => error.reason,
            'reason',
            ReleaseResponseBound.timedOut,
          ),
        ),
      );
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(requests, hasLength(1));
      expectNoCredentialHeaders(requests);
    });
  });

  group('real transport', () {
    test(
      'a mirror channel pointer HEAD carries the versioned user agent',
      () async {
        final server = await _TestServer.start((request, origin) async {
          request.response.headers.set('etag', '"stable-1"');
          await request.response.close();
        });
        addTearDown(server.close);

        final response = await releaseHead('${server.origin}/channel/stable');

        expect(response.statusCode, 200);
        expect(response.headers['etag'], '"stable-1"');
        expect(server.seen.single.method, 'HEAD');
        expect(server.seen.single.userAgent, versionedUserAgent);
        expect(server.seen.single.authorization, isNull);
      },
    );

    test('a channels.json GET carries the versioned user agent', () async {
      final server = await _TestServer.start((request, origin) async {
        request.response.write(jsonEncode({'stable': 'v1.0.0'}));
        await request.response.close();
      });
      addTearDown(server.close);

      final response = await releaseGet('${server.origin}/channels.json');

      expect(response.statusCode, 200);
      expect(jsonDecode(response.body), {'stable': 'v1.0.0'});
      expect(server.seen.single.userAgent, versionedUserAgent);
    });

    for (final status in [302, 307]) {
      test(
        'a $status mirror redirect keeps the user agent and drops credentials',
        () async {
          final server = await _TestServer.start((request, origin) async {
            if (request.uri.path == '/mirror/skin.zip') {
              request.response.statusCode = status;
              request.response.headers.set(
                HttpHeaders.locationHeader,
                '$origin/artifacts/skin.zip',
              );
            } else {
              request.response.add([7, 8, 9]);
            }
            await request.response.close();
          });
          addTearDown(server.close);

          final response = await releaseGet(
            '${server.origin}/mirror/skin.zip',
            headers: {
              'Authorization': 'Bearer ghp-configured-secret',
              'Cookie': 'session=decent-account-secret',
            },
          );

          expect(response.statusCode, 200);
          expect(response.bodyBytes, [7, 8, 9]);
          expect(server.seen.map((request) => request.path), [
            '/mirror/skin.zip',
            '/artifacts/skin.zip',
          ]);
          expect(
            server.seen.map((request) => request.userAgent),
            everyElement(versionedUserAgent),
          );
          expect(
            server.seen.map((request) => request.authorization),
            everyElement(isNull),
          );
          expect(
            server.seen.map((request) => request.cookie),
            everyElement(isNull),
          );
        },
      );
    }

    test('redirect chains stay bounded over a real transport', () async {
      final server = await _TestServer.start((request, origin) async {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          '$origin/loop',
        );
        await request.response.close();
      });
      addTearDown(server.close);

      final response = await releaseGet(
        '${server.origin}/loop',
        maxRedirects: 3,
      );

      expect(response.statusCode, 302);
      expect(server.seen, hasLength(4));
      expect(
        server.seen.map((request) => request.userAgent),
        everyElement(versionedUserAgent),
      );
    });

    test(
      'a caller fallback after an unavailable mirror keeps the user agent',
      () async {
        final server = await _TestServer.start((request, origin) async {
          if (request.uri.path == '/mirror/app.apk') {
            request.response.statusCode = HttpStatus.serviceUnavailable;
          } else {
            request.response.add([1, 1, 1]);
          }
          await request.response.close();
        });
        addTearDown(server.close);

        Future<http.Response> mirrorThenDirect(
          String mirror,
          String direct,
        ) async {
          try {
            final response = await releaseGet(mirror);
            if (response.statusCode == 200) return response;
          } catch (_) {
            // Mirror unavailability falls through to the direct source.
          }
          return releaseGet(direct);
        }

        final response = await mirrorThenDirect(
          '${server.origin}/mirror/app.apk',
          '${server.origin}/github/app.apk',
        );

        expect(response.statusCode, 200);
        expect(response.bodyBytes, [1, 1, 1]);
        expect(server.seen.map((request) => request.path), [
          '/mirror/app.apk',
          '/github/app.apk',
        ]);
        expect(
          server.seen.map((request) => request.userAgent),
          everyElement(versionedUserAgent),
        );
      },
    );

    test(
      'a refused mirror connection still falls back with the user agent',
      () async {
        final server = await _TestServer.start((request, origin) async {
          request.response.add([2, 2, 2]);
          await request.response.close();
        });
        addTearDown(server.close);
        final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final closedOrigin = 'http://${closed.address.address}:${closed.port}';
        await closed.close(force: true);

        Object? mirrorError;
        Future<http.Response?> attempt(String url) async {
          try {
            return await releaseGet(url);
          } catch (error) {
            mirrorError = error;
            return null;
          }
        }

        final response =
            await attempt('$closedOrigin/mirror/app.apk') ??
            await releaseGet('${server.origin}/github/app.apk');

        expect(mirrorError, isNotNull);
        expect(response.statusCode, 200);
        expect(response.bodyBytes, [2, 2, 2]);
        expect(server.seen.single.userAgent, versionedUserAgent);
      },
    );
  });
}
