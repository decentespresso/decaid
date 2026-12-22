import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/skin_feature/skin_publication_bridge.dart'
    show skinPublicationBridgeObjectName, skinPublicationShareStateName;
import 'package:reaprime/src/webui_support/webui_service.dart';

const _validUrl = 'https://decentespresso.com/shot/DE1-123/1700000123';
const _sharePath = '/api/v1/account/shots/share';

String _documentedExample() {
  final doc = File('doc/Skins.md').readAsStringSync();
  final section = doc.indexOf('### Publishing a Shot from a Skin');
  expect(section, greaterThanOrEqualTo(0));
  final start = doc.indexOf('```javascript', section);
  expect(start, greaterThanOrEqualTo(0));
  final end = doc.indexOf('```', start + '```javascript'.length);
  expect(end, greaterThan(start));
  return doc.substring(start + '```javascript'.length, end).trim();
}

const _nodeHarness = r'''
const fs = require('node:fs');
const vm = require('node:vm');

const helperSource = fs.readFileSync(process.argv[2], 'utf8');
const exampleSource = fs.readFileSync(process.argv[3], 'utf8');

const VALID_URL = 'https://decentespresso.com/shot/DE1-123/1700000123';
const SERIAL = 'DE1-123';
const SHOT_ID = '1700000000';

async function runScenario(
  name,
  {
    useHelper = true,
    bridgeReply,
    bridgeThrows = false,
    httpStatus,
    httpBody,
    nonJson = false,
  },
) {
  const events = [];
  const fetchCalls = [];
  const bridgeMessages = [];
  try {
    let bridge;
    if (bridgeReply !== undefined || bridgeThrows) {
      bridge = {
        postMessage(raw) {
          const message = JSON.parse(raw);
          bridgeMessages.push(message);
          if (bridgeThrows) throw new Error('bridge send failed');
          setImmediate(() => {
            if (typeof bridge.onmessage === 'function') {
              bridge.onmessage({
                data: JSON.stringify({ id: message.id, ...bridgeReply }),
              });
            }
          });
        },
      };
    }
    const context = {
      window: bridge ? { decentShotPublication: bridge } : {},
      document: { querySelector: () => ({ content: 'fake-fixture-bearer' }) },
      location: { protocol: 'http:', hostname: 'localhost' },
      fetch: async (url, init) => {
        fetchCalls.push({
          url,
          method: init && init.method,
          headers: init && init.headers,
          body: init && init.body,
        });
        return {
          status: httpStatus,
          json: async () => {
            if (nonJson) throw new SyntaxError('Unexpected token');
            return httpBody;
          },
        };
      },
      showLink: (url) => events.push(['link', url]),
      showMissingShot: () => events.push(['missing']),
      showUnsupportedEndpoint: () => events.push(['unsupported']),
      showOutcomeUnknown: () => events.push(['unknown']),
      showError: (status, body) =>
        events.push(['error', status, body && body.code]),
    };
    vm.createContext(context);
    if (useHelper) vm.runInContext(helperSource, context);
    const runExample = vm.runInContext(
      '(async function(serial, shotId) {\n' + exampleSource + '\n})',
      context,
    );
    await runExample(SERIAL, SHOT_ID);
    return { name, error: null, events, fetchCalls, bridgeMessages };
  } catch (error) {
    return {
      name,
      error: error && error.message ? error.message : String(error),
      events,
      fetchCalls,
      bridgeMessages,
    };
  }
}

(async () => {
  const results = {};
  results.httpSuccess = await runScenario('httpSuccess', {
    httpStatus: 200,
    httpBody: { shared: true, url: VALID_URL },
  });
  results.bridgeSuccess = await runScenario('bridgeSuccess', {
    bridgeReply: { status: 200, body: { shared: true, url: VALID_URL } },
  });
  results.httpMissingShot = await runScenario('httpMissingShot', {
    httpStatus: 404,
    httpBody: { error: 'No such uploaded shot', code: 'shot_not_found' },
  });
  results.httpOldHost404 = await runScenario('httpOldHost404', {
    httpStatus: 404,
    nonJson: true,
  });
  results.httpOldHost405 = await runScenario('httpOldHost405', {
    httpStatus: 405,
    nonJson: true,
  });
  results.oldHostNoHelper = await runScenario('oldHostNoHelper', {
    useHelper: false,
  });
  results.httpAmbiguous = await runScenario('httpAmbiguous', {
    httpStatus: 502,
    httpBody: {
      error: 'The shot may already be public',
      code: 'outcome_unknown',
    },
  });
  results.bridgeFailureNoFallback = await runScenario(
    'bridgeFailureNoFallback',
    { bridgeThrows: true },
  );
  results.invalidSuccessShape = await runScenario('invalidSuccessShape', {
    httpStatus: 200,
    httpBody: { shared: false, url: VALID_URL },
  });
  results.untrustedSuccessUrl = await runScenario('untrustedSuccessUrl', {
    httpStatus: 200,
    httpBody: { shared: true, url: 'https://evil.example/shot/DE1-123/1' },
  });
  results.malformedSameHostUrl = await runScenario('malformedSameHostUrl', {
    httpStatus: 200,
    httpBody: {
      shared: true,
      url: 'https://decentespresso.com/shot/DE1-123/..',
    },
  });
  console.log(JSON.stringify(results));
})().catch((error) => {
  console.error(error && error.stack ? error.stack : error);
  process.exitCode = 1;
});
''';

void main() {
  final script = buildSkinApiJavaScript(port: 24801);

  test('exposes shareShot using the native bridge when present', () {
    expect(script, contains('window.decentApp.shareShot=function('));
    expect(
      script,
      contains('var bridge=window.$skinPublicationBridgeObjectName;'),
    );
    expect(script, contains('typeof bridge.postMessage==="function"'));
    expect(script, contains('bridge.postMessage(JSON.stringify('));
    expect(script, contains('{id:id,serial:serial,shotId:shotId}'));
    expect(script, contains('window.$skinPublicationShareStateName'));
  });

  test('never sends host authority from page JavaScript', () {
    expect(script, isNot(contains('X-Decent-Skin-Context')));
    expect(script, isNot(contains('x-decent-skin-context')));
  });

  test('falls back to the dedicated HTTP route only without a bridge', () {
    expect(script, contains(':8080/api/v1/account/shots/share'));
    expect(script, contains('"Authorization"]="Bearer "+'));
    final bridgeBranch = script.indexOf(
      'typeof bridge.postMessage==="function"',
    );
    final httpBranch = script.indexOf(':8080/api/v1/account/shots/share');
    expect(bridgeBranch, greaterThan(0));
    expect(httpBranch, greaterThan(bridgeBranch));
    expect(script, isNot(contains('/api/v1/account/proxy')));
    expect(script, isNot(contains('account:proxy')));
  });

  test(
    'the emitted helper and documented example handle HTTP and bridge',
    () async {
      final temp = await Directory.systemTemp.createTemp('share_shot_harness');
      addTearDown(() => temp.delete(recursive: true));
      final helperFile = File('${temp.path}/skin-api.js')
        ..writeAsStringSync(script);
      final exampleFile = File('${temp.path}/example.js')
        ..writeAsStringSync(_documentedExample());
      final harnessFile = File('${temp.path}/harness.cjs')
        ..writeAsStringSync(_nodeHarness);

      final result = await Process.run('node', [
        harnessFile.path,
        helperFile.path,
        exampleFile.path,
      ]).timeout(const Duration(seconds: 60));
      expect(
        result.exitCode,
        0,
        reason: 'node harness failed: ${result.stderr}',
      );
      final results =
          jsonDecode(result.stdout as String) as Map<String, dynamic>;
      Map<String, dynamic> scenario(String name) =>
          results[name] as Map<String, dynamic>;
      List<dynamic> events(Map<String, dynamic> entry) =>
          entry['events'] as List<dynamic>;

      final httpSuccess = scenario('httpSuccess');
      expect(events(httpSuccess), [
        ['link', _validUrl],
      ]);
      final httpCalls = httpSuccess['fetchCalls'] as List<dynamic>;
      expect(httpCalls, hasLength(1));
      final call = httpCalls.single as Map<String, dynamic>;
      expect(call['url'], 'http://localhost:8080$_sharePath');
      expect(call['method'], 'POST');
      expect(call['headers'], {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer fake-fixture-bearer',
      });
      expect(jsonDecode(call['body'] as String), {
        'serial': 'DE1-123',
        'shotId': '1700000000',
      });

      final bridgeSuccess = scenario('bridgeSuccess');
      expect(events(bridgeSuccess), [
        ['link', _validUrl],
      ]);
      expect(bridgeSuccess['fetchCalls'], isEmpty);
      final bridgeMessages = bridgeSuccess['bridgeMessages'] as List<dynamic>;
      expect(bridgeMessages, hasLength(1));
      expect(bridgeMessages.single, {
        'id': 1,
        'serial': 'DE1-123',
        'shotId': '1700000000',
      });

      for (final name in ['httpMissingShot']) {
        final entry = scenario(name);
        expect(events(entry), [
          ['missing'],
        ]);
        expect(entry['fetchCalls'], hasLength(1));
      }

      for (final name in ['httpOldHost404', 'httpOldHost405']) {
        final entry = scenario(name);
        expect(entry['error'], isNull, reason: '$name threw ${entry['error']}');
        expect(events(entry), [
          ['unsupported'],
        ]);
        final calls = entry['fetchCalls'] as List<dynamic>;
        expect(calls, hasLength(1));
        expect(
          (calls.single as Map<String, dynamic>)['url'],
          'http://localhost:8080$_sharePath',
        );
      }
      final noHelper = scenario('oldHostNoHelper');
      expect(events(noHelper), [
        ['unsupported'],
      ]);
      expect(noHelper['fetchCalls'], isEmpty);

      final ambiguous = scenario('httpAmbiguous');
      expect(events(ambiguous), [
        ['unknown'],
      ]);
      expect(ambiguous['fetchCalls'], hasLength(1));

      final bridgeFailure = scenario('bridgeFailureNoFallback');
      expect(events(bridgeFailure), [
        ['unknown'],
      ]);
      expect(bridgeFailure['fetchCalls'], isEmpty);
      expect(bridgeFailure['bridgeMessages'], hasLength(1));

      final invalidSuccess = scenario('invalidSuccessShape');
      expect(events(invalidSuccess).single, ['error', 200, null]);
      expect(invalidSuccess['fetchCalls'], hasLength(1));

      for (final name in ['untrustedSuccessUrl', 'malformedSameHostUrl']) {
        final entry = scenario(name);
        expect(entry['error'], isNull);
        expect(events(entry).single, ['error', 200, null]);
        expect(entry['fetchCalls'], hasLength(1));
      }
    },
  );
}
