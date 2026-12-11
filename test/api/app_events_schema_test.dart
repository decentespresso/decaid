import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/app_events_service.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:yaml/yaml.dart';

const String _schemasPrefix = '#/components/schemas/';

final YamlMap _spec =
    loadYaml(File('assets/api/websocket_v1.yml').readAsStringSync()) as YamlMap;

final YamlMap _schemas = (_spec['components'] as YamlMap)['schemas'] as YamlMap;

const Object _noData = Object();

YamlMap _resolved(Object? schema) {
  Object? current = schema;
  while (current is YamlMap && current['\$ref'] != null) {
    final ref = current['\$ref'] as String;
    if (!ref.startsWith(_schemasPrefix)) {
      throw StateError('unresolvable \$ref $ref');
    }
    current = _schemas[ref.substring(_schemasPrefix.length)];
  }
  return current! as YamlMap;
}

bool _admits(Object? schema, Object? value) {
  final node = _resolved(schema);
  final type = node['type'];
  if (type == 'object' && value is! Map) return false;
  if (type == 'array' && value is! List) return false;
  if (type == 'string' && value is! String) return false;
  if (type == 'integer' && value is! int) return false;
  if (type == 'number' && value is! num) return false;
  if (type == 'boolean' && value is! bool) return false;
  final allowed = node['enum'];
  if (allowed is YamlList && !allowed.contains(value)) return false;
  final minimum = node['minimum'];
  if (minimum is num && value is num && value < minimum) return false;
  if (node['type'] != 'object') return true;

  final map = value as Map;
  final required = node['required'];
  if (required is YamlList && required.any((key) => !map.containsKey(key))) {
    return false;
  }
  final properties = node['properties'];
  if (properties is YamlMap) {
    if (map.keys.any((key) => !properties.containsKey(key)) &&
        node['additionalProperties'] == false) {
      return false;
    }
    for (final entry in properties.entries) {
      if (map.containsKey(entry.key) && !_admits(entry.value, map[entry.key])) {
        return false;
      }
    }
  }
  return true;
}

Map<String, Object?> _frame(Object? event, {Object? data = _noData}) => {
  'version': 1,
  'id': 'b8c5b8a0-9c6a-4a29-8102-73c02ab463e5',
  'event': event,
  'timestamp': '2026-11-06T07:10:00Z',
  if (!identical(data, _noData)) 'data': data,
};

void main() {
  final channels = _spec['channels'] as YamlMap;
  final operations = _spec['operations'] as YamlMap;
  final catalogue = {
    AppEventNames.workflowSnapshot,
    AppEventNames.workflowUpdated,
    AppEventNames.webuiServerReady,
    AppEventNames.webuiServerStopped,
  };

  test('the channel is documented at the registered address', () {
    final channel = channels['AppEvents'] as YamlMap;
    expect(channel['address'], AppEventsHandler.path.substring(1));
    expect(channel['address'], 'ws/v1/app/events');
    final description = (channel['description'] as String).toLowerCase();
    expect(description, contains('best-effort'));
    expect(description, contains('snapshot'));
    expect(description, contains('reconnect'));
    expect(description, contains('read-only'));
    expect(description, contains('unknown `event` values'));

    final operation = operations['appEvents'] as YamlMap;
    expect(operation['action'], 'receive');
    expect((operation['channel'] as YamlMap)['\$ref'], '#/channels/AppEvents');
  });

  test('the envelope is open and pins its required typed properties', () {
    final envelope = _resolved(_schemas['AppEventEnvelope']);
    expect(envelope['type'], 'object');
    expect((envelope['required'] as YamlList).toSet(), {
      'version',
      'id',
      'event',
      'timestamp',
    });
    final properties = envelope['properties'] as YamlMap;
    expect(properties.keys.toSet(), {
      'version',
      'id',
      'event',
      'timestamp',
      'data',
    });

    expect(properties['version']['type'], 'integer');
    expect(properties['version']['minimum'], 1);
    expect(properties['version']['example'], AppEventsService.envelopeVersion);
    expect(properties['id']['type'], 'string');
    expect(properties['id']['format'], 'uuid');
    expect(properties['timestamp']['type'], 'string');
    expect(properties['timestamp']['format'], 'date-time');

    final event = properties['event'] as YamlMap;
    expect(event['type'], 'string');
    expect(
      event.keys,
      isNot(contains('enum')),
      reason: 'the event value is open; consumers tolerate unknown events',
    );
    expect((event['examples'] as YamlList).toSet(), catalogue);
    expect(event['description'], contains('unknown'));

    final data = properties['data'] as YamlMap;
    expect(data['type'], 'object');
    expect(data['additionalProperties'], isNot(false));
    for (final keyword in ['oneOf', 'anyOf', 'allOf']) {
      expect(
        data.keys,
        isNot(contains(keyword)),
        reason: 'event-specific payloads are not validated by one union',
      );
    }
    for (final schema in [
      'WorkflowEventData',
      'WebuiServerReadyData',
      'WebuiServerStoppedData',
    ]) {
      expect(data['description'], contains(schema));
    }
  });

  test('the documented catalogue maps each v1 event to its payload schema', () {
    final envelope = _resolved(_schemas['AppEventEnvelope']);
    final mapping = envelope['x-event-data-schemas'] as YamlMap;
    expect(mapping.keys.toSet(), catalogue);
    expect(mapping.keys.toSet(), AppEventNames.values.toSet());
    expect(
      mapping['workflow.snapshot'],
      '#/components/schemas/WorkflowEventData',
    );
    expect(
      mapping['workflow.updated'],
      '#/components/schemas/WorkflowEventData',
    );
    expect(
      mapping['webui.server.ready'],
      '#/components/schemas/WebuiServerReadyData',
    );
    expect(
      mapping['webui.server.stopped'],
      '#/components/schemas/WebuiServerStoppedData',
    );
    for (final ref in mapping.values) {
      expect(
        _schemas.containsKey((ref as String).substring(_schemasPrefix.length)),
        isTrue,
      );
    }
  });

  test('each v1 event documents its exact data payload', () {
    final workflow = _resolved(_schemas['WorkflowEventData']);
    expect((workflow['required'] as YamlList).toSet(), {
      'revision',
      'workflow',
    });
    expect(workflow['properties']['revision']['type'], 'integer');
    expect(workflow['properties']['workflow']['type'], 'object');
    expect(workflow['examples'], isNotEmpty);

    for (final name in ['WebuiServerReadyData', 'WebuiServerStoppedData']) {
      final lifecycle = _resolved(_schemas[name]);
      expect((lifecycle['required'] as YamlList).toSet(), {
        'port',
      }, reason: name);
      expect(lifecycle['properties']['port']['type'], 'integer', reason: name);
      expect(lifecycle['properties']['skinId']['type'], 'string', reason: name);
      expect(lifecycle['examples'], isNotEmpty, reason: name);
    }
  });

  test('the catalogue stays minimal and excludes native view readiness', () {
    final mapping =
        _resolved(_schemas['AppEventEnvelope'])['x-event-data-schemas']
            as YamlMap;

    expect(mapping.keys, hasLength(4));
    expect(
      mapping.keys.whereType<String>().join(' '),
      isNot(contains('skin-view')),
    );
  });

  test(
    'the open envelope admits paired lifecycle, unknown and data-less frames',
    () {
      final envelope = _resolved(_schemas['AppEventEnvelope']);
      final lifecycleData = {'port': 43210, 'skinId': 'streamline'};

      expect(
        _admits(envelope, _frame('webui.server.ready', data: lifecycleData)),
        isTrue,
        reason: 'ready and stopped payloads are structurally identical',
      );
      expect(
        _admits(envelope, _frame('webui.server.stopped', data: lifecycleData)),
        isTrue,
      );
      expect(
        _admits(
          envelope,
          _frame(
            'workflow.updated',
            data: {
              'revision': 7,
              'workflow': {'id': '0f9c2f04'},
            },
          ),
        ),
        isTrue,
      );
      expect(
        _admits(
          envelope,
          _frame(
            'plugin.custom.thing',
            data: {
              'unknown': [1, 2],
            },
          ),
        ),
        isTrue,
        reason: 'unknown events may carry object data',
      );
      expect(_admits(envelope, _frame('app.heartbeat')), isTrue);
      for (final example in envelope['examples'] as YamlList) {
        expect(_admits(envelope, example), isTrue);
      }
    },
  );

  test('the envelope rejects non-object data and malformed frames', () {
    final envelope = _resolved(_schemas['AppEventEnvelope']);
    final ready = _frame('webui.server.ready', data: {'port': 43210});

    for (final data in <Object?>[
      'streamline',
      43210,
      [43210],
      true,
    ]) {
      expect(
        _admits(envelope, _frame('webui.server.ready', data: data)),
        isFalse,
        reason: 'non-object data: $data',
      );
    }
    expect(_admits(envelope, _frame('unknown.event', data: ['x'])), isFalse);
    expect(_admits(envelope, 'not a frame'), isFalse);
    expect(_admits(envelope, ready), isTrue);

    final malformed = <String, Map<String, Object?>>{
      'version type': {...ready, 'version': '1'},
      'id type': {...ready, 'id': 7},
      'event type': {...ready, 'event': 7},
      'timestamp type': {...ready, 'timestamp': 1759700000},
      'missing version': {...ready}..remove('version'),
      'missing id': {...ready}..remove('id'),
      'missing event': {...ready}..remove('event'),
      'missing timestamp': {...ready}..remove('timestamp'),
    };
    for (final entry in malformed.entries) {
      expect(_admits(envelope, entry.value), isFalse, reason: entry.key);
    }
  });

  test('the known payload schemas stay independently precise', () {
    final ready = _resolved(_schemas['WebuiServerReadyData']);
    final stopped = _resolved(_schemas['WebuiServerStoppedData']);
    final workflow = _resolved(_schemas['WorkflowEventData']);

    for (final schema in [ready, stopped]) {
      expect(_admits(schema, {'port': 43210, 'skinId': 'streamline'}), isTrue);
      expect(_admits(schema, {'port': 43210}), isTrue);
      expect(_admits(schema, {'skinId': 'streamline'}), isFalse);
      expect(_admits(schema, {'port': '43210'}), isFalse);
    }
    expect(
      _admits(workflow, {
        'revision': 1,
        'workflow': {'id': '0f9c2f04'},
      }),
      isTrue,
    );
    expect(_admits(workflow, {'revision': 1}), isFalse);
  });

  test('the API and skin docs describe the channel and all events', () {
    for (final path in ['doc/Api.md', 'doc/Skins.md']) {
      final contents = File(path).readAsStringSync();
      expect(contents, contains('/ws/v1/app/events'), reason: path);
      for (final event in catalogue) {
        expect(contents, contains(event), reason: '$path documents $event');
      }
      expect(contents, contains('reconnect'), reason: path);
    }
  });
}
