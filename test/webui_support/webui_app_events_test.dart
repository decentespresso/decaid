import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/app_events_service.dart';
import 'package:reaprime/src/services/webserver/listener_health.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';

Future<int> _freePort() async {
  final server = await HttpServer.bind('0.0.0.0', 0);
  final port = server.port;
  await server.close(force: true);
  return port;
}

Future<({int statusCode, String body, String? location, String? listenerId})>
_request(Uri uri) async {
  final client = HttpClient();
  try {
    final request = await client
        .getUrl(uri)
        .timeout(const Duration(seconds: 1));
    request.followRedirects = false;
    final response = await request.close().timeout(const Duration(seconds: 1));
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 1));
    return (
      statusCode: response.statusCode,
      body: body,
      location: response.headers.value(HttpHeaders.locationHeader),
      listenerId: response.headers.value(listenerIdentityHeader),
    );
  } finally {
    client.close(force: true);
  }
}

Future<bool> _responds(Uri uri) async {
  try {
    await _request(uri);
    return true;
  } catch (_) {
    return false;
  }
}

const _reusedProxyToken = 'a-provider-may-reuse-this-token';

void main() {
  final originalResolveWifiIp = WebUIService.resolveWifiIP;

  late int entryPort;
  late int skinPortStart;
  late Directory skin;
  late Directory otherSkin;
  late WebUIService webUI;
  late List<Map<String, dynamic>> frames;
  late void Function() unsubscribe;

  setUp(() async {
    WebUIService.resolveWifiIP = () async => 'localhost';
    WebUIService.aliasBindBarrier = null;
    WebUIService.servingShutdownBarrier = null;
    WebUIService.entryCloseBarrier = null;
    WebUIService.failedCleanupBarrier = null;
    entryPort = await _freePort();
    skinPortStart = await _freePort();
    WebUIService.skinPortRangeStart = skinPortStart;
    WebUIService.skinPortRangeSize = 1;
    skin = await Directory.systemTemp.createTemp('app_events_skin');
    otherSkin = await Directory.systemTemp.createTemp('app_events_other');
    await File('${skin.path}/index.html').writeAsString('skin');
    await File('${otherSkin.path}/index.html').writeAsString('other skin');
    webUI = WebUIService(listLocalAddresses: () async => const []);
    frames = <Map<String, dynamic>>[];
    unsubscribe = webUI.appEvents.subscribe(
      (frame) => frames.add(jsonDecode(frame) as Map<String, dynamic>),
    );
  });

  tearDown(() async {
    unsubscribe();
    await webUI.stopServing();
    if (skin.existsSync()) await skin.delete(recursive: true);
    if (otherSkin.existsSync()) await otherSkin.delete(recursive: true);
    WebUIService.resolveWifiIP = originalResolveWifiIp;
    WebUIService.aliasBindBarrier = null;
    WebUIService.servingShutdownBarrier = null;
    WebUIService.entryCloseBarrier = null;
    WebUIService.failedCleanupBarrier = null;
    WebUIService.skinPortRangeStart = 24800;
    WebUIService.skinPortRangeSize = 4096;
  });

  Uri skinUri() => Uri.parse('http://127.0.0.1:${webUI.port}/');
  Uri entryUri() => Uri.parse('http://127.0.0.1:$entryPort/');

  List<Map<String, dynamic>> eventsNamed(String name) =>
      frames.where((frame) => frame['event'] == name).toList();

  Map<String, dynamic> dataOf(Map<String, dynamic> frame) =>
      frame['data'] as Map<String, dynamic>;

  test(
    'readiness follows the skin and entry listeners actually serving',
    () async {
      webUI.publicSkinIdProvider = (_) => 'streamline';
      expect(frames, isEmpty);

      await webUI.serveFolderAtPath(skin.path, port: entryPort);

      expect(frames, hasLength(1));
      final event = frames.single;
      expect(event['event'], AppEventNames.webuiServerReady);
      expect(event['version'], AppEventsService.envelopeVersion);
      final data = dataOf(event);
      expect(data['skinId'], 'streamline');
      expect(data['port'], webUI.port);

      expect(await webUI.checkHealth(), isTrue);
      final served = await _request(skinUri());
      expect(served.statusCode, HttpStatus.ok);
      expect(served.body, contains('skin'));
      expect(served.listenerId, isNotNull);
      final entry = await _request(entryUri());
      expect(entry.statusCode, HttpStatus.temporaryRedirect);
      expect(entry.location, 'http://127.0.0.1:${webUI.port}/');
      expect(jsonEncode(frames), isNot(contains(skin.path)));
      expect(
        frames.map((frame) => frame['event']),
        isNot(contains('webui.skin-view.ready')),
        reason:
            'HTTP readiness is announced without native SkinView adoption; '
            'no view-ready event exists',
      );
    },
  );

  test('a failed binding reports no readiness', () async {
    final blocker = await HttpServer.bind('0.0.0.0', entryPort);
    addTearDown(() => blocker.close(force: true));

    await expectLater(
      webUI.serveFolderAtPath(skin.path, port: entryPort),
      throwsA(anything),
    );

    expect(frames, isEmpty);
    expect(webUI.isServing, isFalse);
  });

  test(
    'a failed replacement stops the previous server and announces no new skin',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final ready = eventsNamed(AppEventNames.webuiServerReady).single;
      final servedPort = webUI.port;
      final blockedEntryPort = await _freePort();
      final blocker = await HttpServer.bind('0.0.0.0', blockedEntryPort);
      addTearDown(() => blocker.close(force: true));

      await expectLater(
        webUI.serveFolderAtPath(otherSkin.path, port: blockedEntryPort),
        throwsA(anything),
      );

      expect(eventsNamed(AppEventNames.webuiServerReady), [ready]);
      final stopped = eventsNamed(AppEventNames.webuiServerStopped).single;
      expect(dataOf(stopped)['skinId'], 'skin-a');
      expect(dataOf(stopped)['port'], servedPort);
      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerReady,
        AppEventNames.webuiServerStopped,
      ]);
      expect(webUI.isServing, isFalse);
      expect(
        await _responds(Uri.parse('http://127.0.0.1:$servedPort/')),
        isFalse,
      );

      await webUI.stopServing();
      expect(eventsNamed(AppEventNames.webuiServerStopped), [
        stopped,
      ], reason: 'a stop with nothing serving reports no second shutdown');
    },
  );

  test(
    'a replacement stops the previous server before announcing the new one',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final oldPort = webUI.port;

      await webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
      final newPort = webUI.port;

      expect(newPort, isNot(oldPort));
      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerReady,
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      final ready = eventsNamed(AppEventNames.webuiServerReady);
      final stopped = eventsNamed(AppEventNames.webuiServerStopped).single;
      expect(dataOf(ready.first)['skinId'], 'skin-a');
      expect(dataOf(ready.first)['port'], oldPort);
      expect(dataOf(stopped)['skinId'], 'skin-a');
      expect(dataOf(stopped)['port'], oldPort);
      expect(dataOf(ready.last)['skinId'], 'skin-b');
      expect(dataOf(ready.last)['port'], newPort);
      expect(ready.first['id'], isNot(stopped['id']));
      expect(stopped['id'], isNot(ready.last['id']));
      expect(
        (await _request(entryUri())).location,
        'http://127.0.0.1:$newPort/',
      );
      expect(await webUI.checkHealth(), isTrue);
    },
  );

  test('shutdown reports the previous skin and port after it closed', () async {
    webUI.publicSkinIdProvider = (_) => 'streamline';
    await webUI.serveFolderAtPath(skin.path, port: entryPort);
    final servedPort = webUI.port;

    await webUI.stopServing();

    final stopped = eventsNamed(AppEventNames.webuiServerStopped).single;
    final data = dataOf(stopped);
    expect(data['skinId'], 'streamline');
    expect(data['port'], servedPort);
    expect(frames.last, stopped);
    expect(
      await _responds(Uri.parse('http://127.0.0.1:$servedPort/')),
      isFalse,
    );
    expect(await _responds(entryUri()), isFalse);
    expect(jsonEncode(frames), isNot(contains(skin.path)));

    await webUI.stopServing();
    expect(eventsNamed(AppEventNames.webuiServerStopped), [
      stopped,
    ], reason: 'a repeated stop must not claim a second shutdown');
  });

  test('a stop with no serving listener publishes no stopped event', () async {
    await webUI.stopServing();
    expect(frames, isEmpty);
  });

  test('a restart announces a new ready occurrence', () async {
    webUI.publicSkinIdProvider = (path) =>
        path == skin.path ? 'skin-a' : 'skin-b';
    await webUI.serveFolderAtPath(skin.path, port: entryPort);
    final firstPort = webUI.port;
    await webUI.stopServing();
    await webUI.serveFolderAtPath(otherSkin.path, port: entryPort);

    expect(frames.map((frame) => frame['event']), [
      AppEventNames.webuiServerReady,
      AppEventNames.webuiServerStopped,
      AppEventNames.webuiServerReady,
    ]);
    final ready = eventsNamed(AppEventNames.webuiServerReady);
    expect(ready.first['id'], isNot(ready.last['id']));
    expect(dataOf(ready.first)['skinId'], 'skin-a');
    expect(dataOf(ready.first)['port'], firstPort);
    expect(
      dataOf(eventsNamed(AppEventNames.webuiServerStopped).single)['port'],
      firstPort,
    );
    final data = dataOf(ready.last);
    expect(data['skinId'], 'skin-b');
    expect(data['port'], webUI.port);
    expect(await webUI.checkHealth(), isTrue);
  });

  test('a superseded generation never announces readiness', () async {
    webUI.publicSkinIdProvider = (path) =>
        path == skin.path ? 'skin-a' : 'skin-b';
    final resolverEntered = Completer<void>();
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    WebUIService.resolveWifiIP = () async {
      if (!resolverEntered.isCompleted) resolverEntered.complete();
      await gate.future;
      return 'localhost';
    };
    final superseded = webUI.serveFolderAtPath(skin.path, port: entryPort);
    await resolverEntered.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    expect(
      resolverEntered.isCompleted,
      isTrue,
      reason:
          'the superseded attempt must be inside the injected WiFi resolver '
          'before the winner supersedes it',
    );

    WebUIService.resolveWifiIP = () async => 'localhost';
    await webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
    gate.complete();
    await superseded;

    final ready = eventsNamed(AppEventNames.webuiServerReady);
    expect(ready, hasLength(1));
    expect(dataOf(ready.single)['skinId'], 'skin-b');
    expect(dataOf(ready.single)['port'], webUI.port);
    expect(
      eventsNamed(AppEventNames.webuiServerStopped),
      isEmpty,
      reason: 'cleanup of an attempt that never served must not report a stop',
    );
  });

  test(
    'recovery reports the previous shutdown before the rebound ready',
    () async {
      webUI.publicSkinIdProvider = (_) => 'streamline';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final previousPort = webUI.port;
      final previousReady = eventsNamed(AppEventNames.webuiServerReady).single;
      frames.clear();

      await webUI.closeSkinListenerForTesting();
      final blocker = await HttpServer.bind('0.0.0.0', previousPort);
      addTearDown(() => blocker.close(force: true));
      await webUI.recover();

      expect(webUI.port, isNot(previousPort));
      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      final stopped = frames.first;
      final ready = frames.last;
      expect(dataOf(stopped)['skinId'], 'streamline');
      expect(dataOf(stopped)['port'], previousPort);
      expect(dataOf(ready)['skinId'], 'streamline');
      expect(dataOf(ready)['port'], webUI.port);
      expect(stopped['id'], isNot(previousReady['id']));
      expect(ready['id'], isNot(stopped['id']));
      expect(await webUI.checkHealth(), isTrue);

      frames.clear();
      await webUI.closeEntryListenerForTesting();
      await webUI.recover();
      expect(
        frames,
        isEmpty,
        reason:
            'an entry-only repair keeps the announced skin and port, so it '
            'reports neither a shutdown nor a new readiness',
      );
    },
  );

  test(
    'recovery publishes the shutdown of the previously serving listener',
    () async {
      webUI.publicSkinIdProvider = (_) => 'streamline';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final previousPort = webUI.port;
      frames.clear();

      await webUI.closeSkinListenerForTesting();
      await webUI.recover();

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      final stopped = frames.first;
      expect(dataOf(stopped)['skinId'], 'streamline');
      expect(dataOf(stopped)['port'], previousPort);
      expect(dataOf(frames.last)['port'], webUI.port);
      final stoppedAt = DateTime.parse(stopped['timestamp'] as String);
      final readyAt = DateTime.parse(frames.last['timestamp'] as String);
      expect(stoppedAt.isUtc, isTrue);
      expect(readyAt.isUtc, isTrue);
      expect(
        stoppedAt.isAfter(
          DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
        ),
        isTrue,
        reason: 'the observation timestamp describes when it was emitted',
      );
      expect(stoppedAt.isAfter(readyAt), isFalse);
      expect(await webUI.checkHealth(), isTrue);
    },
  );

  test(
    'a recovery retry reports one shutdown and then the winner ready',
    () async {
      webUI.publicSkinIdProvider = (_) => 'streamline';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final previousPort = webUI.port;
      frames.clear();

      await webUI.closeListenersForTesting();
      final blocker = await HttpServer.bind('0.0.0.0', entryPort);
      await expectLater(webUI.recover(), throwsA(anything));

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
      ]);
      expect(dataOf(frames.single)['skinId'], 'streamline');
      expect(dataOf(frames.single)['port'], previousPort);
      expect(eventsNamed(AppEventNames.webuiServerReady), isEmpty);

      await webUI.closeSkinListenerForTesting();
      await expectLater(webUI.recover(), throwsA(anything));

      expect(
        eventsNamed(AppEventNames.webuiServerStopped),
        hasLength(1),
        reason: 'a replacement that was never announced reports no shutdown',
      );

      await blocker.close(force: true);
      await webUI.recover();

      expect(eventsNamed(AppEventNames.webuiServerStopped), hasLength(1));
      final ready = eventsNamed(AppEventNames.webuiServerReady).single;
      expect(dataOf(ready)['skinId'], 'streamline');
      expect(dataOf(ready)['port'], webUI.port);
      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      expect(await webUI.checkHealth(), isTrue);
    },
  );

  test(
    'recovery after a never-active attempt reports no lifecycle events',
    () async {
      final blocker = await HttpServer.bind('0.0.0.0', entryPort);
      addTearDown(() => blocker.close(force: true));
      await expectLater(
        webUI.serveFolderAtPath(skin.path, port: entryPort),
        throwsA(anything),
      );

      await webUI.recover();
      await webUI.recover();

      expect(frames, isEmpty);
    },
  );

  test(
    'overlapping recoveries report one shutdown and one readiness',
    () async {
      webUI.publicSkinIdProvider = (_) => 'streamline';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final previousPort = webUI.port;
      frames.clear();

      await webUI.closeSkinListenerForTesting();
      final first = webUI.recover();
      final second = webUI.recover();
      await Future.wait([first, second]);

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      expect(dataOf(frames.first)['port'], previousPort);
      expect(dataOf(frames.last)['port'], webUI.port);
      expect(await webUI.checkHealth(), isTrue);
    },
  );

  test(
    'a recovery superseded by a new generation reports one shutdown',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstPort = webUI.port;
      frames.clear();
      await webUI.closeSkinListenerForTesting();

      final recovery = webUI.recover();
      final replacing = webUI.serveFolderAtPath(
        otherSkin.path,
        port: entryPort,
      );
      await Future.wait([recovery, replacing]);

      final stopped = eventsNamed(AppEventNames.webuiServerStopped);
      expect(stopped, hasLength(1));
      expect(dataOf(stopped.single)['skinId'], 'skin-a');
      expect(dataOf(stopped.single)['port'], firstPort);
      final ready = eventsNamed(AppEventNames.webuiServerReady);
      expect(ready, hasLength(1));
      expect(dataOf(ready.single)['skinId'], 'skin-b');
      expect(dataOf(ready.single)['port'], webUI.port);
      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      expect(await webUI.checkHealth(), isTrue);
    },
  );

  test('a stop that overlaps recovery reports the shutdown once', () async {
    webUI.publicSkinIdProvider = (_) => 'streamline';
    await webUI.serveFolderAtPath(skin.path, port: entryPort);
    final previousPort = webUI.port;
    frames.clear();
    await webUI.closeSkinListenerForTesting();

    final recovery = webUI.recover();
    final stopping = webUI.stopServing();
    await Future.wait([recovery, stopping]);

    expect(eventsNamed(AppEventNames.webuiServerReady), isEmpty);
    final stopped = eventsNamed(AppEventNames.webuiServerStopped).single;
    expect(dataOf(stopped)['skinId'], 'streamline');
    expect(dataOf(stopped)['port'], previousPort);
    expect(webUI.isServing, isFalse);
    expect(await webUI.checkHealth(), isFalse);
  });

  test(
    'a retained entry listener that stopped accepting is rebound before ready',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstPort = webUI.port;
      final firstEntryId = (await _request(entryUri())).listenerId;
      frames.clear();

      await webUI.closeEntryListenerForTesting();
      expect(await _responds(entryUri()), isFalse);

      await webUI.serveFolderAtPath(otherSkin.path, port: entryPort);

      final newPort = webUI.port;
      expect(newPort, isNot(firstPort));
      final ready = eventsNamed(AppEventNames.webuiServerReady).single;
      expect(dataOf(ready)['skinId'], 'skin-b');
      expect(dataOf(ready)['port'], newPort);
      final entry = await _request(entryUri());
      expect(entry.statusCode, HttpStatus.temporaryRedirect);
      expect(entry.location, 'http://127.0.0.1:$newPort/');
      expect(entry.listenerId, isNotNull);
      expect(entry.listenerId, isNot(firstEntryId));
      expect(webUI.entryStartCount, 2);
      expect(await webUI.checkHealth(), isTrue);
    },
  );

  test(
    'nothing is announced ready when the entry listener cannot be rebound',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstPort = webUI.port;
      frames.clear();

      await webUI.closeEntryListenerForTesting();
      final blocker = await HttpServer.bind('0.0.0.0', entryPort);
      addTearDown(() => blocker.close(force: true));

      await expectLater(
        webUI.serveFolderAtPath(otherSkin.path, port: entryPort),
        throwsA(anything),
      );

      expect(eventsNamed(AppEventNames.webuiServerReady), isEmpty);
      expect(webUI.isServing, isFalse);
      final stopped = eventsNamed(AppEventNames.webuiServerStopped).single;
      expect(dataOf(stopped)['skinId'], 'skin-a');
      expect(dataOf(stopped)['port'], firstPort);
    },
  );

  test(
    'an internal identity that is a filesystem path is never published',
    () async {
      webUI.skinIdentityProvider = (path) => path;
      webUI.publicSkinIdProvider = (_) => 'streamline';

      await webUI.serveFolderAtPath(skin.path, port: entryPort);

      final ready = eventsNamed(AppEventNames.webuiServerReady).single;
      expect(dataOf(ready)['skinId'], 'streamline');
      expect(jsonEncode(frames), isNot(contains(skin.path)));
      expect(jsonEncode(frames), isNot(contains(Directory.systemTemp.path)));
    },
  );

  test('the served directory name is never a public skin id', () async {
    await webUI.serveFolderAtPath(skin.path, port: entryPort);

    final ready = eventsNamed(AppEventNames.webuiServerReady).single;
    expect(dataOf(ready).containsKey('skinId'), isFalse);
    expect(jsonEncode(frames), isNot(contains(p.basename(skin.path))));
    expect(jsonEncode(frames), isNot(contains(skin.path)));
  });

  test('the registry skin id wins over the directory name', () async {
    final directoryName = p.basename(skin.path);
    webUI.publicSkinIdProvider = (_) => 'net.decent.streamline';

    await webUI.serveFolderAtPath(skin.path, port: entryPort);

    final ready = eventsNamed(AppEventNames.webuiServerReady).single;
    expect(dataOf(ready)['skinId'], 'net.decent.streamline');
    expect(jsonEncode(frames), isNot(contains(directoryName)));
  });

  test('an explicit skin id override is authoritative', () async {
    webUI.skinOverride = const SkinOverride.id('insight');

    await webUI.serveFolderAtPath(skin.path, port: entryPort);

    final ready = eventsNamed(AppEventNames.webuiServerReady).single;
    expect(dataOf(ready)['skinId'], 'insight');
    expect(jsonEncode(frames), isNot(contains(p.basename(skin.path))));
  });

  test(
    'an arbitrary skin path with no known id publishes no skin id',
    () async {
      webUI.skinOverride = SkinOverride.path(skin.path);

      await webUI.serveFolderAtPath(skin.path, port: entryPort);

      final ready = eventsNamed(AppEventNames.webuiServerReady).single;
      expect(dataOf(ready).containsKey('skinId'), isFalse);
    },
  );

  test(
    'a generation-listener stop before ready publishes no candidate event',
    () async {
      Future<void>? stop;
      var requested = false;
      var candidatePort = 0;
      webUI.serveGeneration.addListener(() {
        if (requested) return;
        requested = true;
        candidatePort = webUI.port;
        stop = webUI.stopServing();
      });

      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      await stop;

      expect(
        frames,
        isEmpty,
        reason:
            'a candidate cancelled before its readiness is published reports '
            'neither ready nor stopped',
      );
      expect(webUI.isServing, isFalse);
      expect(await webUI.checkHealth(), isFalse);
      expect(
        await _responds(Uri.parse('http://127.0.0.1:$candidatePort/')),
        isFalse,
      );
      expect(await _responds(entryUri()), isFalse);

      await webUI.stopServing();
      await webUI.recover();
      expect(
        frames,
        isEmpty,
        reason: 'repeated stops and a retry create no orphan events',
      );
    },
  );

  test(
    'a generation-listener stop keeps the previous announced shutdown only',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstReady = eventsNamed(AppEventNames.webuiServerReady).single;
      final firstPort = webUI.port;
      final firstEntryId = (await _request(entryUri())).listenerId;

      Future<void>? stop;
      var requested = false;
      webUI.serveGeneration.addListener(() {
        if (requested) return;
        requested = true;
        stop = webUI.stopServing();
      });

      await webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
      await stop;

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerReady,
        AppEventNames.webuiServerStopped,
      ]);
      final stopped = frames.last;
      expect(dataOf(stopped), {'skinId': 'skin-a', 'port': firstPort});
      expect(stopped['id'], isNot(firstReady['id']));
      expect(webUI.isServing, isFalse);
      expect(await webUI.checkHealth(), isFalse);
      expect(
        await _responds(Uri.parse('http://127.0.0.1:$firstPort/')),
        isFalse,
      );
      expect(firstEntryId, isNotNull);
      expect(await _responds(entryUri()), isFalse);

      await webUI.stopServing();
      await webUI.recover();
      expect(
        frames,
        hasLength(2),
        reason: 'repeated stops and a retry create no orphan events',
      );
    },
  );

  test(
    'a generation superseded by a listener announces only the winner',
    () async {
      Future<void>? next;
      var requested = false;
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      webUI.serveGeneration.addListener(() {
        if (requested) return;
        requested = true;
        next = webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
      });

      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      await next;

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerReady,
      ]);
      final ready = frames.single;
      expect(dataOf(ready)['skinId'], 'skin-b');
      expect(dataOf(ready)['port'], webUI.port);
      expect(await webUI.checkHealth(), isTrue);
      final entry = await _request(entryUri());
      expect(entry.statusCode, HttpStatus.temporaryRedirect);
      expect(entry.location, 'http://127.0.0.1:${webUI.port}/');
      expect(entry.listenerId, isNotNull);
    },
  );

  test(
    'a recovery cancelled by a generation listener keeps the previous shutdown',
    () async {
      webUI.publicSkinIdProvider = (_) => 'streamline';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final previousPort = webUI.port;
      final previousReady = eventsNamed(AppEventNames.webuiServerReady).single;
      frames.clear();

      await webUI.closeSkinListenerForTesting();
      final blocker = await HttpServer.bind('0.0.0.0', previousPort);
      addTearDown(() => blocker.close(force: true));

      Future<void>? stop;
      var requested = false;
      webUI.serveGeneration.addListener(() {
        if (requested) return;
        requested = true;
        stop = webUI.stopServing();
      });

      await webUI.recover();
      await stop;
      final replacementPort = webUI.port;

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
      ]);
      final stopped = frames.single;
      expect(dataOf(stopped), {'skinId': 'streamline', 'port': previousPort});
      expect(stopped['id'], isNot(previousReady['id']));
      expect(replacementPort, isNot(previousPort));
      expect(webUI.isServing, isFalse);
      expect(await webUI.checkHealth(), isFalse);
      expect(
        await _responds(Uri.parse('http://127.0.0.1:$replacementPort/')),
        isFalse,
      );
      expect(await _responds(entryUri()), isFalse);

      await webUI.stopServing();
      await webUI.recover();
      expect(
        frames,
        hasLength(1),
        reason: 'repeated stops and a retry create no orphan events',
      );
    },
  );

  test('a recovery cancelled inside a generation listener publishes no replacement', () async {
    webUI.publicSkinIdProvider = (_) => 'streamline';
    await webUI.serveFolderAtPath(skin.path, port: entryPort);
    final previousPort = webUI.port;
    final previousReady = eventsNamed(AppEventNames.webuiServerReady).single;
    frames.clear();

    await webUI.closeSkinListenerForTesting();
    await webUI.closeEntryListenerForTesting();
    final blocker = await HttpServer.bind('0.0.0.0', previousPort);
    addTearDown(() => blocker.close(force: true));

    var cancelled = false;
    webUI.serveGeneration.addListener(() => cancelled = true);

    await webUI.recover(isCancelled: () => cancelled);
    final replacementPort = webUI.port;

    expect(replacementPort, isNot(previousPort));
    expect(
      await _responds(Uri.parse('http://127.0.0.1:$replacementPort/')),
      isFalse,
      reason: 'a cancelled recovery must close its replacement skin listener',
    );
    expect(
      await _responds(entryUri()),
      isFalse,
      reason: 'a cancelled recovery must close its replacement entry listener',
    );
    expect(webUI.isServing, isFalse);
    expect(await webUI.checkHealth(), isFalse);
    expect(
      frames.map((frame) => frame['event']),
      [AppEventNames.webuiServerStopped],
      reason:
          'only the previous announced shutdown is reported for a cancelled '
          'recovery',
    );
    final stopped = frames.single;
    expect(dataOf(stopped), {'skinId': 'streamline', 'port': previousPort});
    expect(stopped['id'], isNot(previousReady['id']));

    await webUI.stopServing();
    await webUI.recover();
    expect(
      frames,
      hasLength(1),
      reason: 'repeated stops and a retry create no orphan events',
    );
  });

  test(
    'a recovered ready stopped by a subscriber reports the announced shutdown',
    () async {
      webUI.publicSkinIdProvider = (_) => 'streamline';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final previousPort = webUI.port;
      frames.clear();

      await webUI.closeSkinListenerForTesting();
      final blocker = await HttpServer.bind('0.0.0.0', previousPort);
      addTearDown(() => blocker.close(force: true));

      Future<void>? stop;
      final detach = webUI.appEvents.subscribe((frame) {
        if (stop != null) return;
        if (!frame.contains(AppEventNames.webuiServerReady)) return;
        stop = webUI.stopServing();
      });
      addTearDown(detach);

      await webUI.recover();
      await stop;

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
        AppEventNames.webuiServerStopped,
      ]);
      expect(dataOf(frames[0]), {'skinId': 'streamline', 'port': previousPort});
      final recovered = frames[1];
      final stopped = frames[2];
      expect(dataOf(recovered)['port'], isNot(previousPort));
      expect(dataOf(stopped), dataOf(recovered));
      expect(stopped['id'], isNot(recovered['id']));
      expect(webUI.isServing, isFalse);
      expect(await webUI.checkHealth(), isFalse);
      expect(
        await _responds(
          Uri.parse('http://127.0.0.1:${dataOf(recovered)['port']}/'),
        ),
        isFalse,
      );
      expect(await _responds(entryUri()), isFalse);
    },
  );

  test(
    'a stop started by a ready subscriber reports the announced shutdown',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      Future<void>? stop;
      final detach = webUI.appEvents.subscribe((frame) {
        if (stop != null) return;
        if (!frame.contains(AppEventNames.webuiServerReady)) return;
        stop = webUI.stopServing();
      });
      addTearDown(detach);

      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      await stop;

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerReady,
        AppEventNames.webuiServerStopped,
      ]);
      final ready = frames.first;
      final stopped = frames.last;
      expect(dataOf(ready)['skinId'], 'skin-a');
      expect(dataOf(stopped), dataOf(ready));
      expect(stopped['id'], isNot(ready['id']));
      expect(webUI.isServing, isFalse);
      expect(await webUI.checkHealth(), isFalse);
      expect(
        await _responds(
          Uri.parse('http://127.0.0.1:${dataOf(ready)['port']}/'),
        ),
        isFalse,
      );
      expect(await _responds(entryUri()), isFalse);
    },
  );

  test(
    'obsolete entry cleanup keeps the superseding entry listener owned',
    () async {
      final thirdSkin = await Directory.systemTemp.createTemp(
        'app_events_third',
      );
      addTearDown(() async {
        if (thirdSkin.existsSync()) await thirdSkin.delete(recursive: true);
      });
      await File('${thirdSkin.path}/index.html').writeAsString('third skin');
      webUI.publicSkinIdProvider = (path) => path == skin.path
          ? 'skin-a'
          : (path == otherSkin.path ? 'skin-b' : 'skin-c');
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstPort = webUI.port;
      final firstEntryId = (await _request(entryUri())).listenerId;
      await webUI.closeEntryListenerForTesting();

      final held = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      var barrierUsed = false;
      WebUIService.entryCloseBarrier = () async {
        if (barrierUsed) return;
        barrierUsed = true;
        held.complete();
        await release.future;
      };

      final obsolete = webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
      await held.future.timeout(const Duration(seconds: 5));
      WebUIService.entryCloseBarrier = null;

      await webUI.serveFolderAtPath(thirdSkin.path, port: entryPort);
      final winnerPort = webUI.port;
      final winnerEntry = await _request(entryUri());
      expect(winnerEntry.listenerId, isNotNull);
      expect(winnerEntry.listenerId, isNot(firstEntryId));
      expect(await webUI.checkHealth(), isTrue);

      release.complete();
      await obsolete;

      final afterRelease = await _request(entryUri());
      final healthAfterRelease = await webUI.checkHealth();
      final entryStartsAfterRelease = webUI.entryStartCount;
      final eventsAfterRelease = frames.map((frame) => frame['event']).toList();
      final announcedAfterRelease = frames.skip(1).map(dataOf).toList();

      await webUI.stopServing();

      expect(
        await _responds(entryUri()),
        isFalse,
        reason: 'the stop must close the entry listener the winner owns',
      );
      expect(
        await _responds(Uri.parse('http://127.0.0.1:$winnerPort/')),
        isFalse,
        reason: 'the stop must close the winner skin listener',
      );
      expect(afterRelease.statusCode, HttpStatus.temporaryRedirect);
      expect(afterRelease.location, 'http://127.0.0.1:$winnerPort/');
      expect(afterRelease.listenerId, winnerEntry.listenerId);
      expect(healthAfterRelease, isTrue);
      expect(entryStartsAfterRelease, 2);
      expect(eventsAfterRelease, [
        AppEventNames.webuiServerReady,
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      expect(announcedAfterRelease, [
        {'skinId': 'skin-a', 'port': firstPort},
        {'skinId': 'skin-c', 'port': winnerPort},
      ]);
    },
  );

  test('a failed generation revokes its own proxy token', () async {
    final revokedTokens = <String>[];
    var issuedTokens = 0;
    webUI.skinProxyTokenProvider = (_) => 'token-${++issuedTokens}';
    webUI.skinProxyTokenRevoker = () {
      revokedTokens.add(webUI.skinProxyToken!);
    };
    final blocker = await HttpServer.bind('0.0.0.0', entryPort);
    addTearDown(() => blocker.close(force: true));

    await expectLater(
      webUI.serveFolderAtPath(skin.path, port: entryPort),
      throwsA(isA<SocketException>()),
    );

    expect(revokedTokens, ['token-1']);
    expect(webUI.skinProxyToken, isNull);
    expect(webUI.isServing, isFalse);
    expect(await webUI.checkHealth(), isFalse);
    expect(frames, isEmpty);
  });

  Future<void> runObsoleteFailureCleanup({
    required String? Function(String path) tokenProvider,
    required String? expectedTokenAfterRelease,
    required List<String> expectedRevocationsAfterRelease,
  }) async {
    final thirdSkin = await Directory.systemTemp.createTemp('app_events_third');
    addTearDown(() async {
      if (thirdSkin.existsSync()) await thirdSkin.delete(recursive: true);
    });
    await File('${thirdSkin.path}/index.html').writeAsString('third skin');
    webUI.publicSkinIdProvider = (path) => path == skin.path
        ? 'skin-a'
        : (path == otherSkin.path ? 'skin-b' : 'skin-c');
    final revokedTokens = <String>[];
    webUI.skinProxyTokenProvider = tokenProvider;
    webUI.skinProxyTokenRevoker = () {
      revokedTokens.add(webUI.skinProxyToken!);
    };

    await webUI.serveFolderAtPath(skin.path, port: entryPort);
    final previousPort = webUI.port;
    final previousEntryId = (await _request(entryUri())).listenerId;
    await webUI.closeEntryListenerForTesting();
    final blocker = await HttpServer.bind('0.0.0.0', entryPort);
    addTearDown(() => blocker.close(force: true));

    final held = Completer<void>();
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    var barrierUsed = false;
    WebUIService.failedCleanupBarrier = () async {
      if (barrierUsed) return;
      barrierUsed = true;
      held.complete();
      await release.future;
    };

    final replaced = webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
    final failedStart = expectLater(replaced, throwsA(isA<SocketException>()));
    await held.future.timeout(const Duration(seconds: 5));

    final failedPort = webUI.port;
    final failedSkinClosed = !await _responds(
      Uri.parse('http://127.0.0.1:$failedPort/'),
    );
    WebUIService.failedCleanupBarrier = null;
    await blocker.close(force: true);

    await webUI.serveFolderAtPath(thirdSkin.path, port: entryPort);
    final winnerPort = webUI.port;
    final winnerEntryWhileSuspended = await _request(entryUri());
    final winnerHealthyWhileSuspended = await webUI.checkHealth();

    release.complete();
    await failedStart;

    final winnerSkinAfterRelease = await _request(
      Uri.parse('http://127.0.0.1:$winnerPort/'),
    );
    final winnerEntryAfterRelease = await _request(entryUri());
    final servingAfterRelease = webUI.isServing;
    final healthyAfterRelease = await webUI.checkHealth();
    final tokenAfterRelease = webUI.skinProxyToken;
    final revokedAfterRelease = List<String>.from(revokedTokens);

    await webUI.stopServing();

    final entryClosedAfterStop = !await _responds(entryUri());
    final skinClosedAfterStop = !await _responds(
      Uri.parse('http://127.0.0.1:$winnerPort/'),
    );

    expect(
      failedPort,
      isNot(previousPort),
      reason: 'the failed attempt bound its own skin listener',
    );
    expect(
      failedSkinClosed,
      isTrue,
      reason:
          'the failed attempt must close the skin listener it acquired '
          'before its cleanup waits',
    );
    expect(winnerEntryWhileSuspended.listenerId, isNotNull);
    expect(winnerEntryWhileSuspended.listenerId, isNot(previousEntryId));
    expect(
      winnerHealthyWhileSuspended,
      isTrue,
      reason:
          'the superseding generation must be healthy while the obsolete '
          'cleanup is suspended',
    );
    expect(
      servingAfterRelease,
      isTrue,
      reason: 'the superseding generation keeps serving afterwards',
    );
    expect(healthyAfterRelease, isTrue);
    expect(winnerSkinAfterRelease.body, contains('third skin'));
    expect(
      winnerEntryAfterRelease.listenerId,
      winnerEntryWhileSuspended.listenerId,
    );
    expect(winnerEntryAfterRelease.location, 'http://127.0.0.1:$winnerPort/');
    expect(
      tokenAfterRelease,
      expectedTokenAfterRelease,
      reason: 'the superseding generation keeps its own proxy token',
    );
    expect(
      revokedAfterRelease,
      expectedRevocationsAfterRelease,
      reason: 'each superseded generation revoked only the token it replaced',
    );
    expect(
      entryClosedAfterStop,
      isTrue,
      reason:
          'the stop must close the entry listener the superseding generation '
          'owns',
    );
    expect(
      skinClosedAfterStop,
      isTrue,
      reason:
          'the stop must close the skin listener the superseding generation '
          'owns',
    );
    expect(webUI.entryStartCount, 2);
    expect(frames.map((frame) => frame['event']), [
      AppEventNames.webuiServerReady,
      AppEventNames.webuiServerStopped,
      AppEventNames.webuiServerReady,
      AppEventNames.webuiServerStopped,
    ]);
    final ready = eventsNamed(AppEventNames.webuiServerReady);
    final stopped = eventsNamed(AppEventNames.webuiServerStopped);
    expect(dataOf(ready.first), {'skinId': 'skin-a', 'port': previousPort});
    expect(dataOf(stopped.first), dataOf(ready.first));
    expect(stopped.first['id'], isNot(ready.first['id']));
    expect(dataOf(ready.last), {'skinId': 'skin-c', 'port': winnerPort});
    expect(dataOf(stopped.last), dataOf(ready.last));
    expect(stopped.last['id'], isNot(ready.last['id']));
  }

  test(
    'an obsolete failure cleanup keeps the superseding generation serving',
    () async {
      var issuedTokens = 0;
      await runObsoleteFailureCleanup(
        tokenProvider: (_) => 'token-${++issuedTokens}',
        expectedTokenAfterRelease: 'token-3',
        expectedRevocationsAfterRelease: ['token-1', 'token-2'],
      );
    },
  );

  test(
    'an obsolete failure cleanup never revokes a reused token value',
    () async {
      await runObsoleteFailureCleanup(
        tokenProvider: (_) => _reusedProxyToken,
        expectedTokenAfterRelease: _reusedProxyToken,
        expectedRevocationsAfterRelease: [_reusedProxyToken, _reusedProxyToken],
      );
    },
  );

  test(
    'a stop during an overlapping attempt reports only the served generation',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstPort = webUI.port;

      final entered = Completer<void>();
      final release = Completer<void>();
      WebUIService.aliasBindBarrier = () async {
        entered.complete();
        await release.future;
      };
      final superseded = webUI.serveFolderAtPath(
        otherSkin.path,
        port: entryPort,
      );
      await entered.future.timeout(const Duration(seconds: 2));
      final unannouncedPort = webUI.port;

      await webUI.stopServing();
      WebUIService.aliasBindBarrier = null;
      release.complete();
      await superseded;

      final stopped = eventsNamed(AppEventNames.webuiServerStopped);
      expect(stopped, hasLength(1));
      expect(dataOf(stopped.single)['skinId'], 'skin-a');
      expect(dataOf(stopped.single)['port'], firstPort);
      expect(dataOf(stopped.single)['port'], isNot(unannouncedPort));
      expect(eventsNamed(AppEventNames.webuiServerReady), hasLength(1));
      expect(webUI.isServing, isFalse);
    },
  );

  test(
    'an immediate stop and restart reports the shutdown before ready',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstPort = webUI.port;
      final firstReady = eventsNamed(AppEventNames.webuiServerReady).single;

      final stopping = webUI.stopServing();
      final starting = webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
      await Future.wait([stopping, starting]);

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerReady,
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      final stopped = eventsNamed(AppEventNames.webuiServerStopped).single;
      expect(dataOf(stopped)['skinId'], 'skin-a');
      expect(dataOf(stopped)['port'], firstPort);
      final ready = eventsNamed(AppEventNames.webuiServerReady);
      expect(stopped['id'], isNot(firstReady['id']));
      expect(ready.last['id'], isNot(firstReady['id']));
      expect(ready.last['id'], isNot(stopped['id']));
      expect(dataOf(ready.last)['skinId'], 'skin-b');
      expect(dataOf(ready.last)['port'], webUI.port);
      expect(webUI.port, isNot(firstPort));
      final oldPort = await _request(Uri.parse('http://127.0.0.1:$firstPort/'));
      expect(oldPort.statusCode, HttpStatus.temporaryRedirect);
      expect(oldPort.location, 'http://127.0.0.1:$entryPort/');
      expect(
        (await _request(entryUri())).location,
        'http://127.0.0.1:${webUI.port}/',
      );
      expect(await webUI.checkHealth(), isTrue);
    },
  );

  test(
    'a new generation waits for an unreported shutdown before ready',
    () async {
      webUI.publicSkinIdProvider = (path) =>
          path == skin.path ? 'skin-a' : 'skin-b';
      await webUI.serveFolderAtPath(skin.path, port: entryPort);
      final firstPort = webUI.port;
      frames.clear();

      final entered = Completer<void>();
      final release = Completer<void>();
      final joinEntered = Completer<void>();
      Future<void>? observedJoin;
      var joinCompleted = false;
      addTearDown(() {
        webUI.pendingShutdownJoinObserver = null;
        WebUIService.servingShutdownBarrier = null;
        if (!joinEntered.isCompleted) joinEntered.complete();
        if (!release.isCompleted) release.complete();
      });
      WebUIService.servingShutdownBarrier = () async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      };
      final stopping = webUI.stopServing();
      await entered.future.timeout(const Duration(seconds: 2));

      var resolverEntries = 0;
      var resolverEnteredWhileHeld = false;
      var resolverEnteredAfterJoin = false;
      WebUIService.resolveWifiIP = () async {
        resolverEntries++;
        if (!release.isCompleted) resolverEnteredWhileHeld = true;
        if (joinCompleted) resolverEnteredAfterJoin = true;
        return 'localhost';
      };

      webUI.pendingShutdownJoinObserver = (joined) {
        observedJoin = joined;
        joined.whenComplete(() => joinCompleted = true).ignore();
        if (!joinEntered.isCompleted) joinEntered.complete();
      };
      var startingDone = false;
      final starting = webUI
          .serveFolderAtPath(otherSkin.path, port: entryPort)
          .whenComplete(() => startingDone = true);
      await joinEntered.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
      expect(
        observedJoin,
        isNotNull,
        reason:
            'the newer generation must join the pending shutdown future '
            'before it can report ready',
      );

      expect(
        release.isCompleted,
        isFalse,
        reason: 'the shutdown barrier is still held at this point',
      );
      expect(
        joinCompleted,
        isFalse,
        reason:
            'the shutdown join awaited by the newer generation must still be '
            'pending while the previous shutdown is unreported; a generation '
            'that leaves the pending join unawaited is not waiting for the '
            'shutdown and is not discriminated from a real wait',
      );
      expect(
        resolverEntries,
        0,
        reason:
            'the newer generation must not reach the WiFi resolver while the '
            'previous shutdown is still unreported',
      );
      expect(
        resolverEnteredWhileHeld,
        isFalse,
        reason:
            'the WiFi resolver runs only after the pending shutdown join '
            'resolves, so entering it while the shutdown barrier is still held '
            'proves the caller did not await that join',
      );
      expect(
        eventsNamed(AppEventNames.webuiServerReady),
        isEmpty,
        reason:
            'a newer generation must not report ready while the previous '
            'shutdown is still unreported',
      );
      expect(startingDone, isFalse);
      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
      ]);

      WebUIService.servingShutdownBarrier = null;
      release.complete();
      await Future.wait([stopping, starting]);
      await observedJoin!.timeout(const Duration(seconds: 2));
      expect(
        joinCompleted,
        isTrue,
        reason: 'the observed join completes once the shutdown is reported',
      );
      expect(
        resolverEntries,
        greaterThan(0),
        reason: 'the started generation must reach the WiFi resolver',
      );
      expect(
        resolverEnteredWhileHeld,
        isFalse,
        reason:
            'the WiFi resolver must only run after the shutdown is reported',
      );
      expect(
        resolverEnteredAfterJoin,
        isTrue,
        reason:
            'the newer generation reaches the WiFi resolver only after it has '
            'awaited the pending shutdown join, so a resolver entry that '
            'precedes the observed join completion proves the caller did not '
            'await that join',
      );

      expect(frames.map((frame) => frame['event']), [
        AppEventNames.webuiServerStopped,
        AppEventNames.webuiServerReady,
      ]);
      final stopped = eventsNamed(AppEventNames.webuiServerStopped).single;
      expect(dataOf(stopped)['skinId'], 'skin-a');
      expect(dataOf(stopped)['port'], firstPort);
      final ready = eventsNamed(AppEventNames.webuiServerReady).single;
      expect(dataOf(ready)['skinId'], 'skin-b');
      expect(dataOf(ready)['port'], webUI.port);
      expect(await webUI.checkHealth(), isTrue);
      final served = await _request(skinUri());
      expect(served.statusCode, HttpStatus.ok);
      expect(served.body, contains('other skin'));
      expect(served.listenerId, isNotNull);
      final entry = await _request(entryUri());
      expect(entry.statusCode, HttpStatus.temporaryRedirect);
      expect(entry.location, 'http://127.0.0.1:${webUI.port}/');
      expect(entry.listenerId, isNotNull);
    },
  );

  test('overlapping replacements report the previous shutdown before the winner ready', () async {
    final thirdSkin = await Directory.systemTemp.createTemp('app_events_third');
    addTearDown(() async {
      if (thirdSkin.existsSync()) await thirdSkin.delete(recursive: true);
    });
    await File('${thirdSkin.path}/index.html').writeAsString('third skin');
    webUI.publicSkinIdProvider = (path) => path == skin.path
        ? 'skin-a'
        : (path == otherSkin.path ? 'skin-b' : 'skin-c');
    await webUI.serveFolderAtPath(skin.path, port: entryPort);
    final firstPort = webUI.port;
    final firstReady = eventsNamed(AppEventNames.webuiServerReady).single;

    final replaced = webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
    final stopping = webUI.stopServing();
    final winner = webUI.serveFolderAtPath(thirdSkin.path, port: entryPort);
    await Future.wait([replaced, stopping, winner]);

    final stopped = eventsNamed(AppEventNames.webuiServerStopped);
    expect(stopped, hasLength(1));
    expect(dataOf(stopped.single)['skinId'], 'skin-a');
    expect(dataOf(stopped.single)['port'], firstPort);
    final ready = eventsNamed(AppEventNames.webuiServerReady);
    expect(ready, hasLength(2));
    expect(ready.last['id'], isNot(firstReady['id']));
    expect(ready.last['id'], isNot(stopped.single['id']));
    expect(dataOf(ready.last)['skinId'], 'skin-c');
    expect(dataOf(ready.last)['port'], webUI.port);
    expect(frames.map((frame) => frame['event']), [
      AppEventNames.webuiServerReady,
      AppEventNames.webuiServerStopped,
      AppEventNames.webuiServerReady,
    ]);
    expect(await webUI.checkHealth(), isTrue);
  });

  test('an overlapping attempt never reports a stop for a server it never announced', () async {
    webUI.publicSkinIdProvider = (path) => path == skin.path
        ? 'skin-a'
        : (path == otherSkin.path ? 'skin-b' : 'skin-c');
    final thirdSkin = await Directory.systemTemp.createTemp('app_events_third');
    addTearDown(() async {
      if (thirdSkin.existsSync()) await thirdSkin.delete(recursive: true);
    });
    await File('${thirdSkin.path}/index.html').writeAsString('third skin');

    await webUI.serveFolderAtPath(skin.path, port: entryPort);
    final firstPort = webUI.port;

    final entered = Completer<void>();
    final release = Completer<void>();
    WebUIService.aliasBindBarrier = () async {
      entered.complete();
      await release.future;
    };
    final superseded = webUI.serveFolderAtPath(otherSkin.path, port: entryPort);
    await entered.future.timeout(const Duration(seconds: 2));

    WebUIService.aliasBindBarrier = null;
    await webUI.serveFolderAtPath(thirdSkin.path, port: entryPort);
    release.complete();
    await superseded;

    final stopped = eventsNamed(AppEventNames.webuiServerStopped);
    expect(stopped, hasLength(1));
    expect(dataOf(stopped.single)['skinId'], 'skin-a');
    expect(dataOf(stopped.single)['port'], firstPort);
    final ready = eventsNamed(AppEventNames.webuiServerReady);
    expect(ready, hasLength(2));
    expect(dataOf(ready.last)['skinId'], 'skin-c');
    expect(dataOf(ready.last)['port'], webUI.port);
    expect(frames.map((frame) => frame['event']), [
      AppEventNames.webuiServerReady,
      AppEventNames.webuiServerStopped,
      AppEventNames.webuiServerReady,
    ]);
    expect(await webUI.checkHealth(), isTrue);
  });
}
