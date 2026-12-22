import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/mcp/decaid_mcp_controller_bindings.dart';
import 'package:reaprime/src/services/mcp/decaid_mcp_tools.dart';
import 'package:reaprime/src/services/mcp/mcp_server_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_display_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_service_wiring.dart';

import '../../helpers/mock_de1_controller.dart';
import '../../helpers/mock_settings_service.dart';
import '../../helpers/shot_event_storage.dart';
import '../../helpers/test_de1.dart';

class _FakeDecaid {
  final List<DecaidMachineAction> machineActions = [];
  final List<double> yields = [];
  final List<(DecaidDisplayAction, DecaidDisplayTheme?)> displayCalls = [];
  final List<({String? profileId, String? title})> selections = [];
  final List<({String? query, int limit})> profileQueries = [];
  final List<int> shotLimits = [];
  Map<String, dynamic>? weather = {
    'conditionLabel': 'Clear',
    'temperature': 71.5,
  };

  static const profiles = [
    {'id': 'p1', 'title': 'Londinium'},
    {'id': 'p2', 'title': 'Blooming Espresso'},
  ];

  DecaidMcpBindings bindings() => DecaidMcpBindings(
    getMachineStatus: () async => {
      'state': 'idle',
      'substate': 'idle',
      'groupTemperature': 92.1,
    },
    controlMachine: (action) async => machineActions.add(action),
    setTargetYield: (grams) async => yields.add(grams),
    listProfiles: ({String? query, required int limit}) async {
      profileQueries.add((query: query, limit: limit));
      return profiles
          .where(
            (p) =>
                query == null ||
                p['title']!.toLowerCase().contains(query.toLowerCase()),
          )
          .map((p) => Map<String, dynamic>.from(p))
          .toList();
    },
    selectProfile: ({String? profileId, String? title}) async {
      selections.add((profileId: profileId, title: title));
      final match = profiles.where(
        (p) =>
            p['id'] == profileId ||
            p['title']!.toLowerCase() == title?.toLowerCase(),
      );
      return match.isEmpty ? null : Map<String, dynamic>.from(match.first);
    },
    listRecentShots: (limit) async {
      shotLimits.add(limit);
      return List.generate(30, (i) => {'id': 'shot-$i'});
    },
    getShotDetails: (id) async =>
        id == 'shot-1' ? {'id': 'shot-1', 'measurementCount': 120} : null,
    getWeather: () async => weather,
    controlDisplay: (action, theme) async => displayCalls.add((action, theme)),
    getWakeSchedules: () async => [
      {'id': 'w1', 'time': '06:30', 'daysOfWeek': <int>[], 'enabled': true},
    ],
    getWorkflow: () async => {'name': 'Morning', 'targetYield': 36},
  );
}

class _RecordingDe1Controller extends MockDe1Controller {
  final List<MachineState> requested = [];

  _RecordingDe1Controller() : super(controller: DeviceController([]));

  @override
  Future<void> requestMachineState(MachineState state) async =>
      requested.add(state);
}

class _UnusedProfileController implements ProfileController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BrokenTokenStore implements McpAuthTokenStore {
  @override
  Future<String?> read() async => throw StateError('keystore unavailable');

  @override
  Future<void> write(String token) async =>
      throw StateError('keystore unavailable');
}

void main() {
  group('control_machine start policy', () {
    const starts = {
      DecaidMachineAction.espresso: MachineState.espresso,
      DecaidMachineAction.steam: MachineState.steam,
      DecaidMachineAction.hotWater: MachineState.hotWater,
      DecaidMachineAction.flush: MachineState.flush,
    };

    Future<(_RecordingDe1Controller, McpServerService)> serve({
      required bool groupHead,
    }) async {
      final de1 = _RecordingDe1Controller();
      final bindings = DecaidControllerMcpBindings(
        de1Controller: de1,
        workflowController: WorkflowController(),
        profileController: _UnusedProfileController(),
        storage: ShotEventStorage(),
      );
      final mcp = McpServerService();
      addTearDown(mcp.dispose);
      addTearDown(bindings.dispose);
      registerDefaultDecaidMcpTools(
        tools: mcp.registry,
        bindings: bindings.toBindings(),
      );
      de1.de1Subject.add(TestDe1(groupHeadControllerPresent: groupHead));
      await Future<void>.delayed(Duration.zero);
      return (de1, mcp);
    }

    Future<String> control(
      McpServerService mcp,
      DecaidMachineAction action,
    ) async => jsonEncode(
      await mcp.handleJsonRpcMessage({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'control_machine',
          'arguments': {'action': action.wireName},
        },
      }),
    );

    test('refuses every start on a group head machine', () async {
      final (de1, mcp) = await serve(groupHead: true);
      for (final action in starts.keys) {
        final response = await control(mcp, action);
        expect(response, contains('"isError":true'), reason: action.wireName);
        expect(response, contains(groupHeadStartRefusedMessage));
      }
      expect(de1.requested, isEmpty);
    });

    test('still stops, sleeps and wakes a group head machine', () async {
      final (de1, mcp) = await serve(groupHead: true);
      for (final action in [
        DecaidMachineAction.stop,
        DecaidMachineAction.sleep,
        DecaidMachineAction.wake,
      ]) {
        expect(
          await control(mcp, action),
          isNot(contains('"isError":true')),
          reason: action.wireName,
        );
      }
      expect(de1.requested, [
        MachineState.idle,
        MachineState.sleeping,
        MachineState.idle,
      ]);
    });

    test('starts each operation without a group head controller', () async {
      final (de1, mcp) = await serve(groupHead: false);
      for (final action in starts.keys) {
        await control(mcp, action);
      }
      expect(de1.requested, starts.values);
    });
  });

  late McpServerService server;
  late _FakeDecaid fake;
  late http.Client client;
  late Uri mcpUri;
  var nextId = 0;

  setUp(() async {
    fake = _FakeDecaid();
    server = McpServerService();
    registerDefaultDecaidMcpTools(
      tools: server.registry,
      resources: server.resourceRegistry,
      bindings: fake.bindings(),
    );
    await server.start(port: 0);
    client = http.Client();
    mcpUri = Uri.parse('http://127.0.0.1:${server.boundPort}/mcp');
  });

  tearDown(() async {
    client.close();
    await server.stop();
    server.dispose();
  });

  Future<http.Response> post(Object? body, {Map<String, String>? headers}) =>
      client.post(
        mcpUri,
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          ...?headers,
        },
        body: body is String ? body : jsonEncode(body),
      );

  Future<Map<String, dynamic>> rpc(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    final response = await post({
      'jsonrpc': '2.0',
      'id': ++nextId,
      'method': method,
      'params': ?params,
    });
    expect(response.statusCode, 200);
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  Future<(Map<String, dynamic>, bool)> callTool(
    String name, [
    Map<String, dynamic> args = const {},
  ]) async {
    final reply = await rpc('tools/call', {'name': name, 'arguments': args});
    final result = reply['result'] as Map<String, dynamic>;
    final content = (result['content'] as List).single as Map<String, dynamic>;
    expect(content['type'], 'text');
    return (
      jsonDecode(content['text'] as String) as Map<String, dynamic>,
      result['isError'] as bool,
    );
  }

  group('transport', () {
    test('binds an ephemeral port and reports running state', () async {
      expect(server.isRunning, isTrue);
      expect(server.boundPort, isNonZero);
      await server.stop();
      expect(server.isRunning, isFalse);
      expect(server.boundPort, isNull);
    });

    test(
      'initialize returns protocol version, capabilities and server info',
      () async {
        final reply = await rpc('initialize', {
          'protocolVersion': '2025-03-26',
          'capabilities': {},
          'clientInfo': {'name': 'test', 'version': '0'},
        });
        expect(reply['jsonrpc'], '2.0');
        expect(reply['result'], {
          'protocolVersion': '2025-03-26',
          'capabilities': {'tools': {}, 'resources': {}},
          'serverInfo': {'name': 'decaid-tablet', 'version': '1.0.0'},
        });
      },
    );

    test('notifications/initialized is accepted with an empty body', () async {
      final response = await post({
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      });
      expect(response.statusCode, 202);
      expect(response.body, isEmpty);
    });

    test('an empty object is an invalid request, not a notification', () async {
      final response = await post(<String, dynamic>{});
      expect(response.statusCode, 200);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['error']['code'], JsonRpcErrorCode.invalidRequest);
      expect(body['id'], isNull);
    });

    test('a non-string method is an invalid request', () async {
      final response = await post({'jsonrpc': '2.0', 'id': 7, 'method': 42});
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['error']['code'], JsonRpcErrorCode.invalidRequest);
      expect(body['id'], 7);
    });

    test('array params are rejected as invalid params', () async {
      final response = await post({
        'jsonrpc': '2.0',
        'id': 8,
        'method': 'tools/list',
        'params': [1, 2],
      });
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['error']['code'], JsonRpcErrorCode.invalidParams);
      expect(body['id'], 8);
    });

    test('ping returns an empty object', () async {
      final reply = await rpc('ping');
      expect(reply['result'], <String, dynamic>{});
    });

    test('unknown methods return a method-not-found error', () async {
      final reply = await rpc('sampling/createMessage');
      expect(reply['error']['code'], JsonRpcErrorCode.methodNotFound);
    });

    test('malformed JSON returns a parse error', () async {
      final response = await post('{not json');
      expect(response.statusCode, 400);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['error']['code'], JsonRpcErrorCode.parseError);
    });

    test('batches answer each request and skip notifications', () async {
      final response = await post([
        {'jsonrpc': '2.0', 'id': 'a', 'method': 'ping'},
        {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        {'jsonrpc': '2.0', 'id': 'b', 'method': 'tools/list'},
      ]);
      expect(response.statusCode, 200);
      final replies = jsonDecode(response.body) as List;
      expect(replies.map((r) => r['id']), ['a', 'b']);
    });

    test('GET /health lists the registered tools', () async {
      final response = await client.get(
        Uri.parse('http://127.0.0.1:${server.boundPort}/health'),
      );
      expect(response.statusCode, 200);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['status'], 'ok');
      expect(body['server'], 'decaid-mcp');
      expect(body['tools'], contains('get_machine_status'));
    });

    test('OPTIONS /mcp returns CORS headers', () async {
      final request = http.Request('OPTIONS', mcpUri)
        ..headers['Origin'] = 'http://localhost:6274'
        ..headers['Access-Control-Request-Method'] = 'POST';
      final response = await http.Response.fromStream(
        await client.send(request),
      );
      expect(response.statusCode, 204);
      expect(
        response.headers['access-control-allow-origin'],
        'http://localhost:6274',
      );
      expect(
        response.headers['access-control-allow-methods'],
        contains('POST'),
      );
      expect(
        response.headers['access-control-allow-headers'],
        contains('Mcp-Session-Id'),
      );
    });

    test('rejects browser requests from non-local origins', () async {
      final response = await post(
        {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        headers: {'Origin': 'https://evil.example'},
      );
      expect(response.statusCode, 403);
    });

    test('GET /mcp is not supported as an SSE stream', () async {
      final response = await client.get(mcpUri);
      expect(response.statusCode, 405);
    });

    test('requires a bearer token when one is configured', () async {
      final secured = McpServerService(authToken: 'secret-token');
      await secured.start(port: 0);
      addTearDown(() async {
        await secured.stop();
        secured.dispose();
      });
      final uri = Uri.parse('http://127.0.0.1:${secured.boundPort}/mcp');
      final body = jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'});
      final denied = await client.post(uri, body: body);
      expect(denied.statusCode, 401);
      final allowed = await client.post(
        uri,
        body: body,
        headers: {HttpHeaders.authorizationHeader: 'Bearer secret-token'},
      );
      expect(allowed.statusCode, 200);
      final wrong = await client.post(
        uri,
        body: body,
        headers: {HttpHeaders.authorizationHeader: 'Bearer nope'},
      );
      expect(wrong.statusCode, 401);
    });

    test(
      'regenerating the token persists it and revokes the old one',
      () async {
        final store = InMemoryMcpAuthTokenStore('old-token');
        final secured = McpServerService(
          authToken: 'old-token',
          authTokenStore: store,
        );
        await secured.start(port: 0);
        addTearDown(() async {
          await secured.stop();
          secured.dispose();
        });
        expect(secured.canRegenerateAuthToken, isTrue);
        final fresh = await secured.regenerateAuthToken();
        expect(fresh, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(store.token, fresh);
        expect(secured.authToken, fresh);
        final uri = Uri.parse('http://127.0.0.1:${secured.boundPort}/mcp');
        final body = jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'});
        final old = await client.post(
          uri,
          body: body,
          headers: {HttpHeaders.authorizationHeader: 'Bearer old-token'},
        );
        expect(old.statusCode, 401);
        final current = await client.post(
          uri,
          body: body,
          headers: {HttpHeaders.authorizationHeader: 'Bearer $fresh'},
        );
        expect(current.statusCode, 200);
      },
    );
  });

  group('auth token store', () {
    test('generates a 32-byte hex token once and reuses it', () async {
      final store = InMemoryMcpAuthTokenStore();
      final first = await loadOrCreateMcpAuthToken(store);
      expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(store.token, first);
      expect(await loadOrCreateMcpAuthToken(store), first);
    });

    test('generated tokens differ between installs', () {
      expect(generateMcpAuthToken(), isNot(generateMcpAuthToken()));
    });

    test('falls back when secure storage is unavailable', () async {
      final fallback = InMemoryMcpAuthTokenStore();
      final store = FallbackMcpAuthTokenStore(
        primary: _BrokenTokenStore(),
        fallback: fallback,
      );
      final token = await loadOrCreateMcpAuthToken(store);
      expect(fallback.token, token);
      expect(await loadOrCreateMcpAuthToken(store), token);
    });

    test('still returns a token when nothing can persist it', () async {
      final token = await loadOrCreateMcpAuthToken(_BrokenTokenStore());
      expect(token, matches(RegExp(r'^[0-9a-f]{64}$')));
    });
  });

  group('tools', () {
    test('tools/list exposes all default Decaid tools with schemas', () async {
      final reply = await rpc('tools/list');
      final tools = (reply['result']['tools'] as List)
          .cast<Map<String, dynamic>>();
      expect(tools.map((t) => t['name']).toSet(), {
        'get_machine_status',
        'control_machine',
        'set_target_yield',
        'list_profiles',
        'select_profile',
        'list_recent_shots',
        'get_shot_details',
        'get_weather',
        'control_display',
        'get_wake_schedules',
      });
      for (final tool in tools) {
        expect(tool['description'], isNotEmpty);
        expect(tool['inputSchema']['type'], 'object');
      }
      final control = tools.firstWhere((t) => t['name'] == 'control_machine');
      expect(control['inputSchema']['properties']['action']['enum'], [
        'wake',
        'sleep',
        'espresso',
        'steam',
        'hot_water',
        'flush',
        'stop',
        'skip_step',
      ]);
    });

    test('get_machine_status returns the status as JSON text', () async {
      final (result, isError) = await callTool('get_machine_status');
      expect(isError, isFalse);
      expect(result['state'], 'idle');
      expect(result['groupTemperature'], 92.1);
    });

    test('control_machine dispatches every wire action', () async {
      for (final action in DecaidMachineAction.values) {
        final (result, isError) = await callTool('control_machine', {
          'action': action.wireName,
        });
        expect(isError, isFalse);
        expect(result['action'], action.wireName);
      }
      expect(fake.machineActions, DecaidMachineAction.values);
    });

    test('control_machine rejects unknown actions as a tool error', () async {
      final (result, isError) = await callTool('control_machine', {
        'action': 'explode',
      });
      expect(isError, isTrue);
      expect(result['error'], contains('action must be one of'));
      expect(fake.machineActions, isEmpty);
    });

    test('set_target_yield enforces the 5 to 250 gram range', () async {
      final (_, lowError) = await callTool('set_target_yield', {'grams': 4});
      final (_, highError) = await callTool('set_target_yield', {'grams': 251});
      final (ok, okError) = await callTool('set_target_yield', {'grams': 36.5});
      expect(lowError, isTrue);
      expect(highError, isTrue);
      expect(okError, isFalse);
      expect(ok['targetYield'], 36.5);
      expect(fake.yields, [36.5]);
    });

    test('set_target_yield rejects numeric strings', () async {
      final (_, isError) = await callTool('set_target_yield', {'grams': '36'});
      expect(isError, isTrue);
      expect(fake.yields, isEmpty);
    });

    test('set_target_yield rejects NaN and infinity', () async {
      for (final value in [double.nan, double.infinity]) {
        final reply = await server.handleJsonRpcMessage({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {
            'name': 'set_target_yield',
            'arguments': {'grams': value},
          },
        });
        expect(reply!['result']['isError'], isTrue, reason: '$value');
      }
      expect(fake.yields, isEmpty);
    });

    test('list_profiles passes query and clamps limit', () async {
      final (result, _) = await callTool('list_profiles', {
        'query': 'bloom',
        'limit': 500,
      });
      expect(fake.profileQueries.single, (query: 'bloom', limit: 100));
      expect(result['profiles'], [
        {'id': 'p2', 'title': 'Blooming Espresso'},
      ]);
    });

    test('select_profile finds by title and reports misses', () async {
      final (found, foundError) = await callTool('select_profile', {
        'title': 'londinium',
      });
      expect(foundError, isFalse);
      expect(found['profile']['id'], 'p1');

      final (_, missError) = await callTool('select_profile', {
        'profileId': 'nope',
      });
      expect(missError, isTrue);

      final (_, emptyError) = await callTool('select_profile');
      expect(emptyError, isTrue);
    });

    test('list_recent_shots defaults to 10 and truncates results', () async {
      final (result, _) = await callTool('list_recent_shots');
      expect(fake.shotLimits, [10]);
      expect(result['shots'], hasLength(10));
    });

    test('get_shot_details returns the shot or a not-found error', () async {
      final (shot, shotError) = await callTool('get_shot_details', {
        'shotId': 'shot-1',
      });
      expect(shotError, isFalse);
      expect(shot['measurementCount'], 120);
      final (missing, missingError) = await callTool('get_shot_details', {
        'shotId': 'shot-404',
      });
      expect(missingError, isTrue);
      expect(missing['error'], contains('shot-404'));
    });

    test('get_weather reports when weather is not configured', () async {
      final (weather, _) = await callTool('get_weather');
      expect(weather['conditionLabel'], 'Clear');
      fake.weather = null;
      final (_, isError) = await callTool('get_weather');
      expect(isError, isTrue);
    });

    test('control_display validates actions and themes', () async {
      final (_, frameError) = await callTool('control_display', {
        'action': 'photo_frame',
      });
      final (themed, themeError) = await callTool('control_display', {
        'action': 'set_theme',
        'theme': 'dark_glass',
      });
      final (_, missingThemeError) = await callTool('control_display', {
        'action': 'set_theme',
      });
      final (_, badThemeError) = await callTool('control_display', {
        'action': 'wake',
        'theme': 'neon',
      });
      expect(frameError, isFalse);
      expect(themeError, isFalse);
      expect(themed['theme'], 'dark_glass');
      expect(missingThemeError, isTrue);
      expect(badThemeError, isTrue);
      expect(fake.displayCalls, [
        (DecaidDisplayAction.photoFrame, null),
        (DecaidDisplayAction.setTheme, DecaidDisplayTheme.darkGlass),
      ]);
    });

    test('get_wake_schedules returns configured schedules', () async {
      final (result, _) = await callTool('get_wake_schedules');
      expect(result['schedules'], hasLength(1));
      expect(result['schedules'][0]['time'], '06:30');
    });

    test('unknown tools return an invalid-params protocol error', () async {
      final reply = await rpc('tools/call', {'name': 'make_toast'});
      expect(reply['error']['code'], JsonRpcErrorCode.invalidParams);
    });

    test('a handler that throws becomes a tool error result', () async {
      server.registry.register(
        McpToolDefinition(
          name: 'boom',
          description: 'Always fails',
          inputSchema: const {'type': 'object'},
          handler: (_) async => throw StateError('kaput'),
        ),
      );
      final (result, isError) = await callTool('boom');
      expect(isError, isTrue);
      expect(result['error'], 'Internal tool error');
      expect(jsonEncode(result), isNot(contains('kaput')));
      expect(server.recentActivity.first.summary, 'Internal tool error');
    });

    test('a resource that throws returns a generic internal error', () async {
      server.resourceRegistry.register(
        McpResourceDefinition(
          uri: 'decaid://boom',
          name: 'Boom',
          description: 'Always fails',
          read: () async => throw StateError('secret path /data/user/0'),
        ),
      );
      final reply = await rpc('resources/read', {'uri': 'decaid://boom'});
      expect(reply['error']['code'], JsonRpcErrorCode.internalError);
      expect(reply['error']['message'], 'Internal tool error');
    });

    test('unbound callbacks leave their tools unregistered', () {
      final registry = McpToolRegistry();
      registerDefaultDecaidMcpTools(
        tools: registry,
        bindings: DecaidMcpBindings(getMachineStatus: () async => {}),
      );
      expect(registry.names, ['get_machine_status']);
    });
  });

  group('activity', () {
    test('records each tool call and notifies listeners', () async {
      var notifications = 0;
      server.addListener(() => notifications++);
      await callTool('set_target_yield', {'grams': 40});
      await callTool('control_machine', {'action': 'nope'});
      final activity = server.recentActivity;
      expect(activity, hasLength(2));
      expect(activity.first.toolName, 'control_machine');
      expect(activity.first.ok, isFalse);
      expect(activity.last.toolName, 'set_target_yield');
      expect(activity.last.ok, isTrue);
      expect(activity.last.summary, 'Target yield 40 g');
      expect(activity.last.durationMs, greaterThanOrEqualTo(0));
      expect(notifications, 2);
    });

    test('keeps only the 50 most recent entries', () async {
      for (var i = 0; i < 55; i++) {
        await server.handleJsonRpcMessage({
          'jsonrpc': '2.0',
          'id': i,
          'method': 'tools/call',
          'params': {
            'name': 'set_target_yield',
            'arguments': {'grams': 10 + i},
          },
        });
      }
      final activity = server.recentActivity;
      expect(activity, hasLength(mcpActivityCapacity));
      expect(activity.first.summary, 'Target yield 64 g');
      expect(activity.last.summary, 'Target yield 15 g');
    });
  });

  group('resources', () {
    test('resources/list exposes status, workflow and weather', () async {
      final reply = await rpc('resources/list');
      final uris = (reply['result']['resources'] as List)
          .map((r) => r['uri'])
          .toList();
      expect(uris, [
        'decaid://status',
        'decaid://workflow',
        'decaid://weather',
      ]);
    });

    test('resources/read returns JSON contents', () async {
      final reply = await rpc('resources/read', {'uri': 'decaid://workflow'});
      final contents = (reply['result']['contents'] as List).single;
      expect(contents['uri'], 'decaid://workflow');
      expect(contents['mimeType'], 'application/json');
      expect(jsonDecode(contents['text'] as String), {
        'name': 'Morning',
        'targetYield': 36,
      });
    });

    test('resources/read reports unknown resources', () async {
      final reply = await rpc('resources/read', {'uri': 'decaid://nope'});
      expect(reply['error']['code'], JsonRpcErrorCode.resourceNotFound);
    });
  });

  group('display wiring', () {
    test('control_display fails when no tablet shell is attached', () async {
      final display = TabletDisplayController();
      addTearDown(display.dispose);
      final settings = SettingsController(MockSettingsService());
      await expectLater(
        applyMcpDisplayAction(
          DecaidDisplayAction.photoFrame,
          null,
          display: display,
          settings: settings,
        ),
        throwsA(
          isA<McpToolException>().having(
            (e) => e.message,
            'message',
            'Display shell is not attached',
          ),
        ),
      );
    });

    test('control_display forwards commands to an attached shell', () async {
      final display = TabletDisplayController()..attach();
      addTearDown(display.dispose);
      final commands = <TabletDisplayCommand>[];
      final sub = display.commands.listen(commands.add);
      addTearDown(sub.cancel);
      await applyMcpDisplayAction(
        DecaidDisplayAction.photoFrame,
        null,
        display: display,
        settings: SettingsController(MockSettingsService()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(commands, [TabletDisplayCommand.enterPhotoFrame]);
    });
  });

  group('controller adapter helpers', () {
    test('machine actions map to DE1 machine states', () {
      expect(machineStateFor(DecaidMachineAction.wake), MachineState.idle);
      expect(machineStateFor(DecaidMachineAction.sleep), MachineState.sleeping);
      expect(
        machineStateFor(DecaidMachineAction.espresso),
        MachineState.espresso,
      );
      expect(machineStateFor(DecaidMachineAction.steam), MachineState.steam);
      expect(
        machineStateFor(DecaidMachineAction.hotWater),
        MachineState.hotWater,
      );
      expect(machineStateFor(DecaidMachineAction.flush), MachineState.flush);
      expect(machineStateFor(DecaidMachineAction.stop), MachineState.idle);
      expect(
        machineStateFor(DecaidMachineAction.skipStep),
        MachineState.skipStep,
      );
    });

    test('machine snapshots flatten into status JSON', () {
      final json = machineSnapshotStatusJson(
        MachineSnapshot(
          timestamp: DateTime.utc(2026, 12, 20, 7),
          state: const MachineStateSnapshot(
            state: MachineState.espresso,
            substate: MachineSubstate.pouring,
          ),
          flow: 2.1,
          pressure: 8.9,
          targetFlow: 2,
          targetPressure: 9,
          mixTemperature: 91,
          groupTemperature: 92,
          targetMixTemperature: 91.5,
          targetGroupTemperature: 92.5,
          profileFrame: 2,
          steamTemperature: 140,
        ),
      );
      expect(json['state'], 'espresso');
      expect(json['substate'], 'pouring');
      expect(json['pressure'], 8.9);
      expect(json['steamTemperature'], 140);
    });
  });
}
