import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver/request_host.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:shelf/shelf.dart';

Future<int> reservePort() async {
  final server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
  final port = server.port;
  await server.close();
  return port;
}

Future<InternetAddress?> nonLoopbackIpv4Address() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
  );
  return interfaces
      .expand((interface) => interface.addresses)
      .where((address) => !address.isLoopback)
      .firstOrNull;
}

void main() {
  const token = 'abc.123';
  const scriptUrl = 'http://localhost:3000$skinApiScriptPath';
  const scriptTag = '<script src="$scriptUrl"></script>';

  test('handles mixed-case tags without moving the doctype', () {
    const html = '\uFEFF<!doctype html><HTML><HEAD></HEAD><BODY></BODY></HTML>';
    final out = injectSkinApiScriptTag(html, scriptUrl: scriptUrl);

    expect(out, startsWith('\uFEFF<!doctype html>'));
    expect(out, contains('<HEAD>$scriptTag</HEAD>'));
  });

  test('ignores closing-tag text inside scripts', () {
    const html = '''<!doctype html><html><head><script>
const headExample = "</head>";
const bodyExample = "</body>";
</script></head><body></body></html>''';
    final out = injectSkinApiScriptTag(html, scriptUrl: scriptUrl);

    expect(out, contains('const headExample = "</head>";'));
    expect(out, contains('const bodyExample = "</body>";'));
    expect(out, contains('</script>$scriptTag</head>'));
  });

  test('ignores markers inside comments and templates', () {
    const html =
        '<html><head><!-- </head> --><template></head></template></head>'
        '<body><!-- </body> --></body></html>';
    final out = injectSkinApiScriptTag(html, scriptUrl: scriptUrl);

    expect(out, contains('<!-- </head> -->'));
    expect(out, contains('<template></head></template>'));
    expect(out, contains('<!-- </body> -->$scriptTag</body>'));
  });

  test('inserts after a BOM and doctype when head and body are absent', () {
    const html = '\uFEFF<!doctype html>plain text';
    expect(
      injectSkinApiScriptTag(html, scriptUrl: scriptUrl),
      '\uFEFF<!doctype html>${scriptTag}plain text',
    );
  });

  test('injects into an empty document', () {
    expect(injectSkinApiScriptTag('', scriptUrl: scriptUrl), scriptTag);
  });

  test('preserves UTF-8 BOM and declared response encodings', () {
    const html = '<html><head></head><body>caf\u00E9</body></html>';
    final utf8Bytes = [0xEF, 0xBB, 0xBF, ...utf8.encode(html)];
    final utf8Out = injectSkinApiScriptTagBytes(
      utf8Bytes,
      utf8,
      scriptUrl: scriptUrl,
    );
    final latin1Out = injectSkinApiScriptTagBytes(
      latin1.encode(html),
      latin1,
      scriptUrl: scriptUrl,
    );

    expect(utf8Out.take(3), [0xEF, 0xBB, 0xBF]);
    expect(utf8.decode(utf8Out).replaceFirst(scriptTag, ''), html);
    expect(latin1.decode(latin1Out).replaceFirst(scriptTag, ''), html);
  });

  test('builds a static skin API that reads token metadata', () {
    final script = buildSkinApiJavaScript();

    expect(script, contains('window.decentApp'));
    expect(script, contains('tokenMeta.content'));
    expect(script, isNot(contains(token)));
    expect(script, contains(skinExitDashboardUrl));
  });

  test('injects the token as escaped non-executable metadata', () {
    final out = injectSkinApiScriptTag(
      '<head></head>',
      scriptUrl: scriptUrl,
      token: 'a"<&',
    );

    expect(
      out,
      contains('<meta name="reaprime-proxy-token" content="a&quot;&lt;&amp;">'),
    );
  });

  group('serveFolderAtPath offline', () {
    late Directory tempDir;
    late WebUIService service;
    late int entryPort;

    setUp(() async {
      entryPort = await reservePort();
      tempDir = await Directory.systemTemp.createTemp('webui_offline_test');
      await File('${tempDir.path}/index.html')
          .writeAsString('<html><body>test</body></html>');
      service = WebUIService();
    });

    tearDown(() async {
      await service.stopServing();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
      WebUIService.resolveWifiIP = NetworkInfo().getWifiIP;
      WebUIService.resolveHost = InternetAddress.lookup;
      WebUIService.hostResolutionTtl = const Duration(seconds: 30);
    });

    Future<String> getBodyForHost(
      String host, {
      Map<String, String> headers = const {},
    }) async {
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('http://localhost:${service.port}/'),
      );
      request.headers.set(HttpHeaders.hostHeader, '$host:${service.port}');
      headers.forEach(request.headers.set);
      final response = await request.close();
      return response.transform(utf8.decoder).join();
    }

    Future<
      ({int statusCode, String? location, String? cacheControl, String body})
    >
    getRedirect(
      int port,
      String host,
      String path, {
      String? connectHost,
      Map<String, String> headers = const {},
    }) async {
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('http://${connectHost ?? 'localhost'}:$port$path'),
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.hostHeader, '$host:$port');
      headers.forEach(request.headers.set);
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return (
        statusCode: response.statusCode,
        location: response.headers.value(HttpHeaders.locationHeader),
        cacheControl: response.headers.value(HttpHeaders.cacheControlHeader),
        body: body,
      );
    }

    test('never serves the host installation identity file', () async {
      File('${tempDir.path}/.rea_installation_id')
          .writeAsStringSync('host-only-id');
      final nested = Directory('${tempDir.path}/assets')..createSync();
      File('${nested.path}/.rea_installation_id')
          .writeAsStringSync('host-only-nested-id');
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      Future<({int statusCode, String body})> getPath(String path) async {
        final client = HttpClient();
        addTearDown(client.close);
        final request = await client.getUrl(
          Uri.parse('http://localhost:${service.port}$path'),
        );
        final response = await request.close();
        return (
          statusCode: response.statusCode,
          body: await response.transform(utf8.decoder).join(),
        );
      }

      final index = await getPath('/index.html');
      expect(index.statusCode, HttpStatus.ok);
      expect(index.body, contains('<html><body>test'));
      expect(index.body, isNot(contains('host-only')));
      for (final path in [
        '/.rea_installation_id',
        '/%2Erea_installation_id',
        '/.REA_INSTALLATION_ID',
        '/assets/.rea_installation_id',
        '/./.rea_installation_id',
      ]) {
        final response = await getPath(path);
        expect(response.statusCode, HttpStatus.notFound, reason: path);
        expect(response.body, isNot(contains('host-only')), reason: path);
      }
    });

    test('protects the skin API across origins', () async {
      const lanIp = '192.168.50.20';
      WebUIService.resolveWifiIP = () async => lanIp;
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      await File('${tempDir.path}/index.html').writeAsString(
        '<html><head><meta http-equiv="Content-Security-Policy" '
        'content="script-src \'self\'"><base href="https://example.invalid/">'
        '</head><body>test</body></html>',
      );
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path);

      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('http://localhost:${service.port}/'),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      expect(
        body,
        contains(
          '<script src="http://localhost:${service.port}$skinApiScriptPath">'
          '</script>',
        ),
      );
      expect(body, contains("script-src 'self'"));
      expect(body, contains('content="$token"'));
      expect(response.headers.value(HttpHeaders.acceptRangesHeader), isNull);
      expect(response.headers.value(HttpHeaders.lastModifiedHeader), isNull);

      final lanRequest = await client.getUrl(
        Uri.parse('http://localhost:${service.port}/'),
      );
      lanRequest.headers.set(HttpHeaders.hostHeader, '$lanIp:${service.port}');
      final lanResponse = await lanRequest.close();
      final lanBody = await lanResponse.transform(utf8.decoder).join();
      expect(
        lanBody,
        contains(
          '<script src="http://$lanIp:${service.port}$skinApiScriptPath">'
          '</script>',
        ),
      );

      final untrustedRequest = await client.getUrl(
        Uri.parse('http://localhost:${service.port}/'),
      );
      untrustedRequest.headers.set(
        HttpHeaders.hostHeader,
        'example.invalid:${service.port}',
      );
      final untrustedResponse = await untrustedRequest.close();
      final untrustedBody = await untrustedResponse
          .transform(utf8.decoder)
          .join();
      expect(untrustedBody, isNot(contains('reaprime-proxy-token')));
      expect(untrustedBody, isNot(contains(skinApiScriptPath)));

      final scriptRequest = await client.getUrl(
        Uri.parse('http://localhost:${service.port}$skinApiScriptPath'),
      );
      final scriptResponse = await scriptRequest.close();
      final script = await scriptResponse.transform(utf8.decoder).join();

      expect(scriptResponse.statusCode, HttpStatus.ok);
      expect(
        scriptResponse.headers.contentType?.mimeType,
        'application/javascript',
      );
      expect(
        scriptResponse.headers.value('cross-origin-resource-policy'),
        'same-origin',
      );
      expect(script, contains('window.decentApp'));
      expect(script, isNot(contains(token)));
    });

    test('switching skins rotates both browser origin and token', () async {
      final secondDir = await Directory.systemTemp.createTemp(
        'webui_second_skin',
      );
      addTearDown(() => secondDir.delete(recursive: true));
      await File('${secondDir.path}/index.html')
          .writeAsString('<html><body>second</body></html>');
      var generation = 0;
      service.skinProxyTokenProvider = (_) => 'token-${++generation}';

      await service.serveFolderAtPath(tempDir.path);
      final firstPort = service.port;
      final firstToken = service.skinProxyToken;
      await service.serveFolderAtPath(secondDir.path);

      expect(service.port, isNot(firstPort));
      expect(service.skinProxyToken, isNot(firstToken));

      final client = HttpClient();
      addTearDown(client.close);
      final aliasRequest = await client.getUrl(
        Uri.parse('http://localhost:$firstPort/'),
      );
      aliasRequest.followRedirects = false;
      final aliasResponse = await aliasRequest.close();
      await aliasResponse.drain<void>();
      expect(aliasResponse.statusCode, HttpStatus.temporaryRedirect);
      expect(
        aliasResponse.headers.value(HttpHeaders.locationHeader),
        'http://localhost:3000/',
      );
      final entryRequest = await client.getUrl(
        Uri.parse('http://localhost:3000/'),
      );
      entryRequest.followRedirects = false;
      final entryResponse = await entryRequest.close();
      expect(entryResponse.statusCode, HttpStatus.temporaryRedirect);
      expect(
        entryResponse.headers.value(HttpHeaders.locationHeader),
        'http://localhost:${service.port}/',
      );
      final request = await client.getUrl(
        Uri.parse('http://localhost:${service.port}/'),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      expect(body, contains('content="token-2"'));
      expect(body, isNot(contains('token-1')));
    });

    test('stopping the server revokes the served skin token', () async {
      var revocations = 0;
      service.skinProxyTokenProvider = (_) => token;
      service.skinProxyTokenRevoker = () => revocations++;
      await service.serveFolderAtPath(tempDir.path);

      await service.stopServing();

      expect(revocations, 1);
      expect(service.skinProxyToken, isNull);
    });

    test('accepts another local interface address', () async {
      const wifiIp = '192.168.50.20';
      const ethernetIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => wifiIp;
      service = WebUIService(listLocalAddresses: () async => [ethernetIp]);
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost(ethernetIp);

      expect(body, contains('content="$token"'));
      expect(
        body,
        contains(
          '<script src="http://$ethernetIp:${service.port}$skinApiScriptPath">'
          '</script>',
        ),
      );
    });

    test('rejects a stale cached WiFi address', () async {
      const staleWifiIp = '192.168.50.20';
      WebUIService.resolveWifiIP = () async => staleWifiIp;
      service = WebUIService(listLocalAddresses: () async => ['10.0.0.7']);
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost(staleWifiIp);

      expect(body, isNot(contains('reaprime-proxy-token')));
      expect(body, isNot(contains(skinApiScriptPath)));
    });

    test('skin pages may only be framed by their own origin', () async {
      const lanIp = '192.168.50.20';
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('http://localhost:${service.port}/'),
      );
      request.headers.set(HttpHeaders.hostHeader, '$lanIp:${service.port}');
      final response = await request.close();
      await response.drain<void>();

      expect(response.statusCode, 200);
      expect(
        response.headers.value('content-security-policy'),
        "frame-ancestors 'self'",
      );
    });

    test('accepts the cached WiFi address when enumeration fails', () async {
      const wifiIp = '192.168.50.20';
      WebUIService.resolveWifiIP = () async => wifiIp;
      service = WebUIService(
        listLocalAddresses: () async => throw Exception('unavailable'),
      );
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost(wifiIp);

      expect(body, contains('content="$token"'));
      expect(body, contains(skinApiScriptPath));
    });

    test(
      'API browser origins use the cached WiFi address when enumeration fails',
      () async {
        const wifiIp = '192.168.50.20';
        WebUIService.resolveWifiIP = () async => wifiIp;
        service = WebUIService(
          listLocalAddresses: () async => throw Exception('unavailable'),
        );
        await service.serveFolderAtPath(tempDir.path, port: entryPort);
        final origins = extensionManagementBrowserOrigins(
          service,
          apiListenerPort: () => 8080,
        );

        expect(await service.currentBrowserOriginAddresses(), {wifiIp});
        expect(await origins.admitsBrowserHost(wifiIp), isTrue);
        expect(
          await origins.classify(
            'http://$wifiIp:${service.port}',
            requestHost: wifiIp,
          ),
          BrowserOriginVerdict.trusted,
        );
        expect(await origins.admitsBrowserHost('192.168.50.21'), isFalse);
      },
    );

    test('LAN browser API requests complete while enumeration hangs', () async {
      const wifiIp = '192.168.50.20';
      WebUIService.resolveWifiIP = () async => wifiIp;
      service = WebUIService(
        listLocalAddresses: () => Completer<List<String>>().future,
      );
      await service.serveFolderAtPath(tempDir.path, port: entryPort);
      final handler = browserAdmissionMiddleware(
        extensionManagementBrowserOrigins(service, apiListenerPort: () => 8080),
      )((_) => Response.ok('reached'));
      final request = Request(
        'GET',
        Uri.parse('http://$wifiIp:8080/api/v1/machine/state'),
        headers: {
          'host': '$wifiIp:8080',
          'origin': 'http://$wifiIp:${service.port}',
          'referer': 'http://$wifiIp:${service.port}/',
          'sec-fetch-site': 'same-site',
        },
      );

      fakeAsync((async) {
        Response? response;
        Future.sync(() => handler(request)).then((r) => response = r);
        async.elapse(const Duration(seconds: 1));
        expect(response?.statusCode, 200);
      });
    });

    test('skin pages and the entry redirect complete while enumeration '
        'hangs', () async {
      const wifiIp = '192.168.50.20';
      WebUIService.resolveWifiIP = () async => wifiIp;
      service = WebUIService(
        listLocalAddresses: () => Completer<List<String>>().future,
        deviceAddressTimeout: Duration.zero,
      );
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost(wifiIp);
      expect(body, contains('content="$token"'));
      expect(body, contains(skinApiScriptPath));

      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('http://localhost:$entryPort/'),
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.hostHeader, '$wifiIp:$entryPort');
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, HttpStatus.temporaryRedirect);
      expect(
        response.headers.value(HttpHeaders.locationHeader),
        'http://$wifiIp:${service.port}/',
      );
    });

    test('rejects an arbitrary host', () async {
      WebUIService.resolveWifiIP = () async => '192.168.50.20';
      WebUIService.resolveHost = (_) async =>
          throw const SocketException('unresolvable');
      service = WebUIService(listLocalAddresses: () async => ['10.0.0.7']);
      service.allowedHostNamesProvider = () => ['example.invalid'];
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost('example.invalid');

      expect(body, contains('<body>test</body>'));
      expect(body, isNot(contains('reaprime-proxy-token')));
      expect(body, isNot(contains(skinApiScriptPath)));
    });

    test('serves a resolving LAN hostname the script without the token', () async {
      const lanIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (host) async => host == 'decent.local'
          ? [InternetAddress(lanIp)]
          : throw const SocketException('unresolvable');
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost('decent.local');

      expect(
        body,
        contains(
          '<script src="http://decent.local:${service.port}$skinApiScriptPath">'
          '</script>',
        ),
      );
      expect(body, isNot(contains('reaprime-proxy-token')));
      expect(body, isNot(contains(token)));
    });

    test('keeps the token for a literal device address', () async {
      const lanIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (_) async => [InternetAddress(lanIp)];
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost(lanIp);

      expect(body, contains('content="$token"'));
      expect(body, contains(skinApiScriptPath));
    });

    test('forwarding headers cannot borrow a device address', () async {
      const lanIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (_) async => [];
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      for (final headers in [
        {'x-forwarded-host': '$lanIp:${service.port}'},
        {'forwarded': 'host=$lanIp:${service.port}'},
      ]) {
        for (final host in ['rebind.attacker.example', lanIp]) {
          final body = await getBodyForHost(host, headers: headers);
          expect(body, isNot(contains('reaprime-proxy-token')), reason: host);
          expect(body, isNot(contains(token)), reason: host);
          expect(body, isNot(contains(skinApiScriptPath)), reason: host);
        }
      }
      expect(await getBodyForHost(lanIp), contains('content="$token"'));
    });

    test('the entry redirect ignores forwarding headers', () async {
      const lanIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (_) async => [];
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('http://localhost:$entryPort/'),
      );
      request.followRedirects = false;
      request.headers
        ..set(HttpHeaders.hostHeader, 'rebind.attacker.example:$entryPort')
        ..set('x-forwarded-host', '$lanIp:$entryPort');
      final response = await request.close();
      await response.drain<void>();

      expect(response.statusCode, HttpStatus.forbidden);
    });

    test('every skin port refuses a host name that is not admitted', () async {
      const lanIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (_) async => [InternetAddress(lanIp)];
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      service.allowedHostNamesProvider = () => ['Decent.LAN.'];
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      Future<int> statusOf(String method, int port, String host) async {
        final client = HttpClient();
        addTearDown(client.close);
        final request = await client.open(method, 'localhost', port, '/');
        request.followRedirects = false;
        request.headers.set(HttpHeaders.hostHeader, '$host:$port');
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode == HttpStatus.forbidden) {
          expect(jsonDecode(body), {
            'error': unadmittedHostError,
            'remedy': unadmittedHostRemedy,
          });
        }
        return response.statusCode;
      }

      for (final port in [service.port, entryPort]) {
        for (final method in ['GET', 'POST']) {
          expect(
            await statusOf(method, port, 'rebind.attacker.example'),
            HttpStatus.forbidden,
            reason: '$method $port',
          );
        }
        await expectLater(
          WebSocket.connect(
            'ws://localhost:$port/',
            headers: {'host': 'rebind.attacker.example:$port'},
          ),
          throwsA(isA<WebSocketException>()),
        );
      }
      for (final host in [lanIp, 'localhost', 'decent.local', 'decent.lan']) {
        expect(
          await statusOf('GET', service.port, host),
          HttpStatus.ok,
          reason: host,
        );
        expect(
          await statusOf('GET', entryPort, host),
          HttpStatus.temporaryRedirect,
          reason: host,
        );
      }
    });

    test('re-resolves a hostname after its cached entry expires', () async {
      const lanIp = '10.0.0.7';
      var resolves = false;
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.hostResolutionTtl = Duration.zero;
      WebUIService.resolveHost = (_) async => resolves
          ? [InternetAddress(lanIp)]
          : throw const SocketException('temporary failure');
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      expect(
        await getBodyForHost('decent.local'),
        isNot(contains(skinApiScriptPath)),
      );

      resolves = true;

      expect(await getBodyForHost('decent.local'), contains(skinApiScriptPath));
    });

    test('rechecks cached addresses against the current interfaces', () async {
      const lanIp = '10.0.0.7';
      var interfaces = [lanIp];
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (_) async => [InternetAddress(lanIp)];
      service = WebUIService(listLocalAddresses: () async => interfaces);
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      expect(await getBodyForHost('decent.local'), contains(skinApiScriptPath));

      interfaces = ['10.0.0.9'];

      expect(
        await getBodyForHost('decent.local'),
        isNot(contains(skinApiScriptPath)),
      );
    });

    test('rejects a hostname that resolves elsewhere', () async {
      WebUIService.resolveWifiIP = () async => '10.0.0.7';
      WebUIService.resolveHost = (_) async => [
        InternetAddress('93.184.216.34'),
      ];
      service = WebUIService(listLocalAddresses: () async => ['10.0.0.7']);
      service.allowedHostNamesProvider = () => ['rebound.example'];
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      final body = await getBodyForHost('rebound.example');

      expect(body, contains('<body>test</body>'));
      expect(body, isNot(contains('reaprime-proxy-token')));
      expect(body, isNot(contains(skinApiScriptPath)));
    });

    test(
      'entry redirect sends a LAN hostname to the numeric address',
      () async {
        const lanIp = '10.0.0.7';
        WebUIService.resolveWifiIP = () async => lanIp;
        WebUIService.resolveHost = (_) async => [InternetAddress(lanIp)];
        service = WebUIService(listLocalAddresses: () async => [lanIp]);
        await service.serveFolderAtPath(tempDir.path, port: entryPort);

        final response = await getRedirect(entryPort, 'decent.local', '/');

        expect(response.statusCode, HttpStatus.temporaryRedirect);
        expect(
          response.location,
          'http://127.0.0.1:${service.port}/',
          reason: 'a hostname is canonicalised to the numeric address',
        );
      },
    );

    test('admitted hostnames with failing device DNS redirect to a numeric '
        'device address', () async {
      const lanIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (host) async {
        if (host.startsWith('throw')) {
          throw const SocketException('unresolvable');
        }
        return const <InternetAddress>[];
      };
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      service.allowedHostNamesProvider = () => ['throw.home', 'empty.home'];
      service.skinProxyToken = token;
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      const path = '/settings?tab=network&x=1';
      for (final host in [
        'throw.local',
        'empty.local',
        'throw.home',
        'empty.home',
      ]) {
        final response = await getRedirect(entryPort, host, path);
        expect(response.statusCode, HttpStatus.temporaryRedirect, reason: host);
        expect(response.cacheControl, 'no-store', reason: host);
        expect(
          response.location,
          'http://127.0.0.1:${service.port}$path',
          reason: host,
        );
      }

      final body = await getBodyForHost('empty.home');
      expect(body, contains('<body>test</body>'));
      expect(body, isNot(contains('reaprime-proxy-token')));
      expect(body, isNot(contains(token)));
      expect(body, isNot(contains(skinApiScriptPath)));
    });

    test(
      'unresolved admitted hostname uses a safe device address or is refused',
      () async {
        final lanAddress = await nonLoopbackIpv4Address();
        if (lanAddress == null) {
          markTestSkipped(
            'No non-loopback IPv4 address; the LAN peer case was not exercised',
          );
          return;
        }
        const deviceIp = '10.0.0.7';
        WebUIService.resolveWifiIP = () async => deviceIp;
        WebUIService.resolveHost = (_) async =>
            throw const SocketException('unresolvable');
        for (final devices in [
          [deviceIp],
          <String>[],
        ]) {
          service = WebUIService(listLocalAddresses: () async => devices);
          await service.serveFolderAtPath(tempDir.path, port: entryPort);
          final response = await getRedirect(
            entryPort,
            'p85pro.local',
            '/status?x=1',
            connectHost: lanAddress.address,
          );
          await service.stopServing();
          if (devices.isEmpty) {
            expect(response.statusCode, HttpStatus.notFound);
            expect(response.location, isNull);
            expect(response.body, 'Not found');
          } else {
            expect(response.statusCode, HttpStatus.temporaryRedirect);
            expect(response.cacheControl, 'no-store');
            expect(
              response.location,
              'http://$deviceIp:${service.port}/status?x=1',
              reason: 'the target is the device address, not the client peer',
            );
          }
        }
      },
    );

    test('inactive alias redirects unresolved names and equivalent local IPv6 '
        'spellings', () async {
      const deviceIp = '10.0.0.7';
      const localAddress = 'fd00::64';
      WebUIService.resolveWifiIP = () async => deviceIp;
      WebUIService.resolveHost = (_) async =>
          throw const SocketException('unresolvable');
      service = WebUIService(
        listLocalAddresses: () async => [deviceIp, localAddress],
      );
      service.allowedHostNamesProvider = () => ['p85pro.home'];
      await service.serveFolderAtPath(tempDir.path, port: entryPort);
      final aliasPort = service.port;

      final secondDir = await Directory.systemTemp.createTemp(
        'webui_second_skin',
      );
      addTearDown(() => secondDir.delete(recursive: true));
      await File('${secondDir.path}/index.html')
          .writeAsString('<html><body>second</body></html>');
      await service.serveFolderAtPath(secondDir.path, port: entryPort);

      final response = await getRedirect(
        aliasPort,
        'p85pro.home',
        '/settings?x=1',
      );

      expect(response.statusCode, HttpStatus.temporaryRedirect);
      expect(response.cacheControl, 'no-store');
      expect(response.location, 'http://127.0.0.1:$entryPort/settings?x=1');

      const equivalent = 'fd00:0:0:0:0:0:0:64';
      const foreign = 'fd00:0:0:0:0:0:0:65';
      for (final (port, targetPort) in [
        (entryPort, service.port),
        (aliasPort, entryPort),
      ]) {
        final local = await getRedirect(port, '[$equivalent]', '/path?x=1');
        expect(local.statusCode, HttpStatus.temporaryRedirect, reason: '$port');
        expect(
          local.location,
          'http://[$equivalent]:$targetPort/path?x=1',
          reason: '$port',
        );

        final foreignResponse = await getRedirect(
          port,
          '[$foreign]',
          '/path?x=1',
        );
        expect(
          foreignResponse.statusCode,
          HttpStatus.notFound,
          reason: '$port',
        );
        expect(foreignResponse.location, isNull, reason: '$port');
      }
    });

    test('entry redirect keeps refusing unadmitted, forwarded, foreign numeric '
        'and off-device hosts', () async {
      const lanIp = '10.0.0.7';
      WebUIService.resolveWifiIP = () async => lanIp;
      WebUIService.resolveHost = (host) async => host == 'rebound.example'
          ? [InternetAddress('93.184.216.34')]
          : throw const SocketException('unresolvable');
      service = WebUIService(listLocalAddresses: () async => [lanIp]);
      service.allowedHostNamesProvider = () => ['rebound.example'];
      await service.serveFolderAtPath(tempDir.path, port: entryPort);

      for (final (host, status) in [
        ('rebind.attacker.example', HttpStatus.forbidden),
        ('203.0.113.10', HttpStatus.notFound),
        ('rebound.example', HttpStatus.notFound),
      ]) {
        final response = await getRedirect(entryPort, host, '/');
        expect(response.statusCode, status, reason: host);
        if (status == HttpStatus.notFound) {
          expect(response.location, isNull, reason: host);
        }
      }

      for (final headers in [
        {'x-forwarded-host': '$lanIp:$entryPort'},
        {'forwarded': 'host=$lanIp:$entryPort'},
      ]) {
        final response = await getRedirect(
          entryPort,
          'p85pro.local',
          '/',
          headers: headers,
        );
        expect(response.statusCode, HttpStatus.notFound, reason: '$headers');
        expect(response.location, isNull, reason: '$headers');
      }

      for (final (host, target) in [
        ('localhost', 'localhost'),
        ('LOCALHOST', 'localhost'),
        (lanIp, lanIp),
      ]) {
        final response = await getRedirect(entryPort, host, '/path?z=1');
        expect(response.statusCode, HttpStatus.temporaryRedirect, reason: host);
        expect(
          response.location,
          'http://$target:${service.port}/path?z=1',
          reason: host,
        );
      }
    });

    test('falls back to localhost when getWifiIP throws (gh#337)', () async {
      WebUIService.resolveWifiIP = () async => throw Exception('no wifi');

      await service.serveFolderAtPath(tempDir.path);

      expect(service.isServing, isTrue);
      expect(service.deviceIp(), 'localhost');
    });

    test('falls back to localhost when getWifiIP does not return', () async {
      WebUIService.resolveWifiIP = () => Completer<String?>().future;
      service = WebUIService(
        wifiIpResolutionTimeout: const Duration(milliseconds: 10),
      );

      await service.serveFolderAtPath(tempDir.path);

      expect(service.isServing, isTrue);
      expect(service.deviceIp(), 'localhost');
    });

    test('falls back to localhost when getWifiIP returns null', () async {
      WebUIService.resolveWifiIP = () async => null;

      await service.serveFolderAtPath(tempDir.path);

      expect(service.isServing, isTrue);
      expect(service.deviceIp(), 'localhost');
    });

    test('re-resolves the WiFi address after an offline start', () async {
      const lanIp = '10.0.0.7';
      var online = false;
      WebUIService.resolveWifiIP = () async => online ? lanIp : null;

      await service.serveFolderAtPath(tempDir.path);
      expect(service.deviceIp(), 'localhost');

      online = true;
      await service.serveFolderAtPath(tempDir.path);

      expect(service.deviceIp(), lanIp);
    });

    test(
      'falls back to localhost when getWifiIP returns empty string',
      () async {
        WebUIService.resolveWifiIP = () async => '';

        await service.serveFolderAtPath(tempDir.path);

        expect(service.isServing, isTrue);
        expect(service.deviceIp(), 'localhost');
      },
    );
  });
}
