import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_device_surface_authority.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:yaml/yaml.dart';

Map<String, dynamic> manifestJson({
  Object? surfaces,
  List<String> permissions = const ['api'],
  List<String> endpoints = const ['setup', 'diag', 'prefs'],
  String id = 'surface.owner',
}) => {
  'id': id,
  'name': 'Surface owner',
  'version': '1.0.0',
  'apiVersion': 1,
  'settings': <String, dynamic>{},
  'author': 'Test',
  'description': 'Plugin-level surfaces',
  'permissions': permissions,
  'api': [
    for (final endpoint in endpoints)
      {'id': endpoint, 'type': 'http', 'data': <String, dynamic>{}},
    {'id': 'events', 'type': 'websocket', 'data': <String, dynamic>{}},
  ],
  'surfaces': ?surfaces,
};

void main() {
  const validSurfaces = [
    {'id': 'setup', 'role': 'setup', 'endpoint': 'setup', 'label': 'Set up'},
    {'id': 'settings', 'role': 'settings', 'endpoint': 'prefs'},
    {'id': 'diagnostics', 'role': 'diagnostics', 'endpoint': 'diag'},
  ];

  test('parses setup, settings and diagnostics surfaces', () {
    final manifest = PluginManifest.fromJson(
      manifestJson(surfaces: validSurfaces),
    );

    expect(manifest.surfaces.map((surface) => surface.role), [
      'setup',
      'settings',
      'diagnostics',
    ]);
    expect(manifest.toJson()['surfaces'], validSurfaces);
    expect(
      PluginManifest.fromJson(manifest.toJson()).surfaces.length,
      validSurfaces.length,
    );
  });

  test('a manifest without surfaces is unchanged', () {
    final manifest = PluginManifest.fromJson(manifestJson());

    expect(manifest.surfaces, isEmpty);
    expect(manifest.toJson().containsKey('surfaces'), isFalse);
  });

  final invalid = <String, Map<String, dynamic>>{
    'not an array': manifestJson(surfaces: {'id': 'setup'}),
    'unknown role': manifestJson(
      surfaces: [
        {'id': 'x', 'role': 'wizard', 'endpoint': 'setup'},
      ],
    ),
    'duplicate setup': manifestJson(
      surfaces: [
        {'id': 'a', 'role': 'setup', 'endpoint': 'setup'},
        {'id': 'b', 'role': 'setup', 'endpoint': 'prefs'},
      ],
    ),
    'duplicate settings': manifestJson(
      surfaces: [
        {'id': 'a', 'role': 'settings', 'endpoint': 'setup'},
        {'id': 'b', 'role': 'settings', 'endpoint': 'prefs'},
      ],
    ),
    'duplicate id': manifestJson(
      surfaces: [
        {'id': 'a', 'role': 'setup', 'endpoint': 'setup'},
        {'id': 'a', 'role': 'diagnostics', 'endpoint': 'diag'},
      ],
    ),
    'undeclared endpoint': manifestJson(
      surfaces: [
        {'id': 'setup', 'role': 'setup', 'endpoint': 'missing'},
      ],
    ),
    'websocket endpoint': manifestJson(
      surfaces: [
        {'id': 'setup', 'role': 'setup', 'endpoint': 'events'},
      ],
    ),
    'reserved host route': manifestJson(
      endpoints: ['settings'],
      surfaces: [
        {'id': 'setup', 'role': 'setup', 'endpoint': 'settings'},
      ],
    ),
    'missing api permission': manifestJson(
      permissions: const [],
      surfaces: [
        {'id': 'setup', 'role': 'setup', 'endpoint': 'setup'},
      ],
    ),
    'extra key': manifestJson(
      surfaces: [
        {
          'id': 'setup',
          'role': 'setup',
          'endpoint': 'setup',
          'href': 'https://evil.example/',
        },
      ],
    ),
    'too many': manifestJson(
      surfaces: [
        for (var i = 0; i < 9; i++)
          {'id': 'd$i', 'role': 'diagnostics', 'endpoint': 'diag'},
      ],
    ),
    'unpaired high surrogate id': manifestJson(
      surfaces: [
        {'id': 'diag\uD800', 'role': 'diagnostics', 'endpoint': 'diag'},
      ],
    ),
    'unpaired low surrogate id': manifestJson(
      surfaces: [
        {'id': 'diag\uDC00', 'role': 'diagnostics', 'endpoint': 'diag'},
      ],
    ),
  };
  for (final entry in invalid.entries) {
    test('rejects ${entry.key}', () {
      expect(
        () => PluginManifest.fromJson(entry.value),
        throwsA(isA<FormatException>()),
      );
    });
  }

  test('driver surfaces still reject the setup role', () {
    expect(
      () => PluginDeviceSurface.fromJson({
        'id': 'setup',
        'role': 'setup',
        'endpoint': 'setup',
      }),
      throwsA(isA<FormatException>()),
    );
  });

  test('links resolve to same-origin plugin endpoints without a device', () {
    final manifest = PluginManifest.fromJson(
      manifestJson(id: 'surface owner', surfaces: validSurfaces),
    );

    expect(pluginSurfaceLinks(manifest), [
      {
        'id': 'setup',
        'role': 'setup',
        'label': 'Set up',
        'href': '/api/v1/plugins/surface%20owner/setup?ui=1&surface=setup',
      },
      {
        'id': 'settings',
        'role': 'settings',
        'href': '/api/v1/plugins/surface%20owner/prefs?ui=1&surface=settings',
      },
      {
        'id': 'diagnostics',
        'role': 'diagnostics',
        'href': '/api/v1/plugins/surface%20owner/diag?ui=1&surface=diagnostics',
      },
    ]);
  });

  test('surface ids survive the id-to-query round trip', () {
    final ids = [
      'diagnostics',
      'diag-😀',
      'diag space',
      'diag%2Fid',
      'diag.label',
    ];
    final manifest = PluginManifest.fromJson(
      manifestJson(
        id: 'surface owner',
        endpoints: ['diag1', 'diag2', 'diag3', 'diag4', 'diag5'],
        surfaces: [
          for (var i = 0; i < ids.length; i++)
            {'id': ids[i], 'role': 'diagnostics', 'endpoint': 'diag${i + 1}'},
        ],
      ),
    );
    final links = pluginSurfaceLinks(manifest);
    expect(links, hasLength(ids.length));
    for (var i = 0; i < ids.length; i++) {
      final href = Uri.parse('http://localhost:8080')
          .resolve(links[i]['href']!);
      expect(href.queryParameters['surface'], ids[i]);
      expect(href.pathSegments.last, 'diag${i + 1}');
    }
  });

  test('OpenAPI separates manifest declarations from host surface links', () {
    final spec =
        loadYaml(File('assets/api/rest_v1.yml').readAsStringSync()) as YamlMap;
    final schemas = (spec['components'] as YamlMap)['schemas'] as YamlMap;
    final manifestSchema = schemas['PluginManifest'] as YamlMap;
    final responseSurfaces =
        (manifestSchema['properties'] as YamlMap)['surfaces'] as YamlMap;
    expect(
      (responseSurfaces['items'] as YamlMap)['\$ref'],
      '#/components/schemas/PluginSurfaceLink',
    );

    final declaration = schemas['PluginSurfaceDeclaration'] as YamlMap;
    expect(declaration['additionalProperties'], isFalse);
    expect((declaration['required'] as YamlList).toList(), [
      'id',
      'role',
      'endpoint',
    ]);
    final declarationProperties = (declaration['properties'] as YamlMap).keys
        .cast<String>()
        .toSet();
    expect(declarationProperties, {'id', 'role', 'endpoint', 'label'});
    expect(
      ((declaration['properties'] as YamlMap)['role'] as YamlMap)['enum'],
      ['setup', 'settings', 'diagnostics'],
    );

    final link = schemas['PluginSurfaceLink'] as YamlMap;
    expect(link['additionalProperties'], isFalse);
    expect((link['required'] as YamlList).toList(), ['id', 'role', 'href']);
    final linkProperties = (link['properties'] as YamlMap).keys
        .cast<String>()
        .toSet();
    expect(linkProperties, {'id', 'role', 'label', 'href'});
    expect(((link['properties'] as YamlMap)['role'] as YamlMap)['enum'], [
      'setup',
      'settings',
      'diagnostics',
    ]);

    for (final surface in validSurfaces) {
      final keys = PluginDeviceSurface.fromJson(
        surface,
        roles: PluginDeviceSurface.pluginRoles,
      ).toJson().keys;
      expect(keys, containsAll((declaration['required'] as YamlList)));
      expect(keys.every(declarationProperties.contains), isTrue);
    }
    final manifest = PluginManifest.fromJson(
      manifestJson(surfaces: validSurfaces),
    );
    for (final surface in pluginSurfaceLinks(manifest)) {
      expect(surface.keys, containsAll((link['required'] as YamlList)));
      expect(surface.keys.every(linkProperties.contains), isTrue);
    }
  });
}
