import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/network/local_mdns_resolver.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart';
import 'package:reaprime/src/tablet_ui/screensaver_webhook_notifier.dart';
import 'package:reaprime/src/tablet_ui/tablet_display_controller.dart';

import '../helpers/mock_settings_service.dart';

class _RecordedRequest {
  final String method;
  final Uri url;
  final Map<String, String> headers;
  final String body;

  _RecordedRequest({
    required this.method,
    required this.url,
    required this.headers,
    required this.body,
  });

  Map<String, dynamic> get jsonBody => jsonDecode(body) as Map<String, dynamic>;
}

class _FakeLocalMdnsResolver implements LocalMdnsResolver {
  final Future<String?> Function(String host) _handler;
  final List<String> resolvedHosts = [];

  _FakeLocalMdnsResolver(this._handler);

  @override
  Future<String?> resolve(String host) {
    resolvedHosts.add(host);
    return _handler(host);
  }
}

void main() {
  late MockSettingsService settingsService;
  late SettingsController settings;
  late TabletDisplayController display;

  setUp(() async {
    settingsService = MockSettingsService();
    settings = SettingsController(settingsService);
    await settings.loadSettings();
    display = TabletDisplayController();
  });

  tearDown(() {
    display.dispose();
  });

  test('default webhook URL setting matches Home Assistant contract', () async {
    expect(
      settings.homeAssistantScreensaverWebhookUrl,
      'http://homeassistant.local:8123/api/webhook/decaid_coffee_bar_screensaver',
    );

    await settings.setHomeAssistantScreensaverWebhookUrl('  ');
    expect(settings.homeAssistantScreensaverWebhookUrl, '');
    expect(await settingsService.homeAssistantScreensaverWebhookUrl(), '');

    await settings.setHomeAssistantScreensaverWebhookUrl(
      ' http://192.168.1.50:8123/api/webhook/custom ',
    );
    expect(
      settings.homeAssistantScreensaverWebhookUrl,
      'http://192.168.1.50:8123/api/webhook/custom',
    );
  });

  test('does not fire on startup, initial attach, detach, or non-photoFrame transitions', () async {
    final requests = <_RecordedRequest>[];
    final client = MockClient((request) async {
      requests.add(
        _RecordedRequest(
          method: request.method,
          url: request.url,
          headers: request.headers,
          body: request.body,
        ),
      );
      return http.Response('', 200);
    });
    final resolver = _FakeLocalMdnsResolver((_) async => '192.168.1.50');
    final notifier = ScreensaverWebhookNotifier(
      display: display,
      settings: settings,
      httpClient: client,
      mdnsResolver: resolver,
    );

    display.attach(initialMode: TabletDisplayMode.home);
    display.reportMode(TabletDisplayMode.live);
    display.reportMode(TabletDisplayMode.summary);
    display.reportMode(TabletDisplayMode.panel);
    display.reportMode(TabletDisplayMode.home);
    display.detach();
    display.attach(initialMode: TabletDisplayMode.photoFrame);
    await notifier.settled;

    expect(requests, isEmpty);
    expect(resolver.resolvedHosts, isEmpty);

    notifier.dispose();
  });

  test(
    'fires exact JSON payloads only when crossing photoFrame boundary',
    () async {
      final requests = <_RecordedRequest>[];
      final client = MockClient((request) async {
        requests.add(
          _RecordedRequest(
            method: request.method,
            url: request.url,
            headers: request.headers,
            body: request.body,
          ),
        );
        return http.Response('', 200);
      });
      final resolver = _FakeLocalMdnsResolver((_) async => '192.168.1.50');
      final notifier = ScreensaverWebhookNotifier(
        display: display,
        settings: settings,
        httpClient: client,
        mdnsResolver: resolver,
      );

      display.attach(initialMode: TabletDisplayMode.home);
      display.reportMode(TabletDisplayMode.photoFrame);
      display.reportMode(TabletDisplayMode.home);
      display.reportMode(TabletDisplayMode.live);
      display.reportMode(TabletDisplayMode.photoFrame);
      display.reportMode(TabletDisplayMode.live);
      await notifier.settled;

      expect(requests, hasLength(4));

      for (final req in requests) {
        expect(req.method, 'POST');
        expect(req.url.toString(), defaultHomeAssistantScreensaverWebhookUrl);
        expect(req.headers['content-type'], contains('application/json'));
        expect(req.headers.containsKey('authorization'), isFalse);
      }

      expect(requests[0].jsonBody, {'active': false, 'mode': 'photo_frame'});
      expect(requests[1].jsonBody, {'active': true, 'mode': 'home'});
      expect(requests[2].jsonBody, {'active': false, 'mode': 'photo_frame'});
      expect(requests[3].jsonBody, {'active': true, 'mode': 'live'});
      expect(resolver.resolvedHosts, isEmpty);

      notifier.dispose();
    },
  );

  test('resolves .local via mDNS when DNS fails, caches IP, and re-resolves on cached IP failure', () async {
    final requestedUrls = <String>[];
    var resolvedIp = '192.168.1.42';
    var failOldIp = false;

    final client = MockClient((request) async {
      requestedUrls.add(request.url.toString());
      if (request.url.host == 'homeassistant.local') {
        throw const SocketException(
          "Failed host lookup: 'homeassistant.local'",
        );
      }
      if (failOldIp && request.url.host == '192.168.1.42') {
        throw const SocketException('Connection refused');
      }
      return http.Response('', 200);
    });

    final resolver = _FakeLocalMdnsResolver((host) async => resolvedIp);
    final notifier = ScreensaverWebhookNotifier(
      display: display,
      settings: settings,
      httpClient: client,
      mdnsResolver: resolver,
    );

    display.attach(initialMode: TabletDisplayMode.home);

    display.reportMode(TabletDisplayMode.photoFrame);
    await notifier.settled;

    expect(requestedUrls, [
      'http://homeassistant.local:8123/api/webhook/decaid_coffee_bar_screensaver',
      'http://192.168.1.42:8123/api/webhook/decaid_coffee_bar_screensaver',
    ]);
    expect(resolver.resolvedHosts, ['homeassistant.local']);

    display.reportMode(TabletDisplayMode.home);
    await notifier.settled;

    expect(requestedUrls, [
      'http://homeassistant.local:8123/api/webhook/decaid_coffee_bar_screensaver',
      'http://192.168.1.42:8123/api/webhook/decaid_coffee_bar_screensaver',
      'http://192.168.1.42:8123/api/webhook/decaid_coffee_bar_screensaver',
    ]);
    expect(resolver.resolvedHosts, ['homeassistant.local']);

    failOldIp = true;
    resolvedIp = '192.168.1.99';
    display.reportMode(TabletDisplayMode.photoFrame);
    await notifier.settled;

    expect(requestedUrls, [
      'http://homeassistant.local:8123/api/webhook/decaid_coffee_bar_screensaver',
      'http://192.168.1.42:8123/api/webhook/decaid_coffee_bar_screensaver',
      'http://192.168.1.42:8123/api/webhook/decaid_coffee_bar_screensaver',
      'http://192.168.1.42:8123/api/webhook/decaid_coffee_bar_screensaver',
      'http://192.168.1.99:8123/api/webhook/decaid_coffee_bar_screensaver',
    ]);
    expect(resolver.resolvedHosts, [
      'homeassistant.local',
      'homeassistant.local',
    ]);

    display.reportMode(TabletDisplayMode.home);
    await notifier.settled;

    expect(
      requestedUrls.last,
      'http://192.168.1.99:8123/api/webhook/decaid_coffee_bar_screensaver',
    );
    expect(resolver.resolvedHosts, hasLength(2));

    notifier.dispose();
  });

  test('does not fire when webhook URL is empty or invalid', () async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response('', 200);
    });
    final resolver = _FakeLocalMdnsResolver((_) async => '192.168.1.50');
    final notifier = ScreensaverWebhookNotifier(
      display: display,
      settings: settings,
      httpClient: client,
      mdnsResolver: resolver,
    );

    display.attach(initialMode: TabletDisplayMode.home);

    await settings.setHomeAssistantScreensaverWebhookUrl('');
    display.reportMode(TabletDisplayMode.photoFrame);
    await notifier.settled;

    await settings.setHomeAssistantScreensaverWebhookUrl('not-a-valid-url');
    display.reportMode(TabletDisplayMode.home);
    await notifier.settled;

    expect(requests, isEmpty);
    expect(resolver.resolvedHosts, isEmpty);

    notifier.dispose();
  });

  test(
    'swallows timeouts, HTTP errors, and mDNS failures without throwing',
    () async {
      var attempt = 0;
      final client = MockClient((request) async {
        attempt++;
        if (attempt == 1) {
          return Future<http.Response>.delayed(
            const Duration(milliseconds: 200),
            () => http.Response('', 200),
          );
        }
        if (attempt == 2) {
          return http.Response('server error', 500);
        }
        throw const SocketException('network unreachable');
      });

      final resolver = _FakeLocalMdnsResolver((_) async => null);
      final notifier = ScreensaverWebhookNotifier(
        display: display,
        settings: settings,
        httpClient: client,
        mdnsResolver: resolver,
        timeout: const Duration(milliseconds: 20),
      );

      await settings.setHomeAssistantScreensaverWebhookUrl(
        'http://192.168.1.50:8123/api/webhook/test',
      );
      display.attach(initialMode: TabletDisplayMode.home);

      display.reportMode(TabletDisplayMode.photoFrame);
      await notifier.settled;

      display.reportMode(TabletDisplayMode.home);
      await notifier.settled;

      await settings.setHomeAssistantScreensaverWebhookUrl(
        defaultHomeAssistantScreensaverWebhookUrl,
      );
      display.reportMode(TabletDisplayMode.photoFrame);
      await notifier.settled;

      expect(attempt, 3);
      expect(resolver.resolvedHosts, ['homeassistant.local']);

      notifier.dispose();
    },
  );

  test('dispose stops listening to display controller', () async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response('', 200);
    });
    final notifier = ScreensaverWebhookNotifier(
      display: display,
      settings: settings,
      httpClient: client,
      mdnsResolver: _FakeLocalMdnsResolver((_) async => null),
    );

    display.attach(initialMode: TabletDisplayMode.home);
    notifier.dispose();

    display.reportMode(TabletDisplayMode.photoFrame);
    await notifier.settled;

    expect(requests, isEmpty);
  });

  test(
    'BonsoirHomeAssistantMdnsResolver helpers normalize hosts and prefer IPv4',
    () {
      expect(
        BonsoirHomeAssistantMdnsResolver.normalizeHost('HomeAssistant.local.'),
        'homeassistant.local',
      );
      expect(
        BonsoirHomeAssistantMdnsResolver.selectPreferredAddress([
          'fe80::1',
          '192.168.1.42',
        ]),
        '192.168.1.42',
      );
      expect(
        BonsoirHomeAssistantMdnsResolver.selectPreferredAddress(['fe80::1']),
        'fe80::1',
      );
      expect(
        BonsoirHomeAssistantMdnsResolver.selectPreferredAddress(const []),
        isNull,
      );
    },
  );
}
