import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_ble_matcher.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

void main() {
  test(
    'complete absent name is negative while unavailable name is unknown',
    () {
      final matcher = PluginBleMatcher.fromJson({
        'name': {'exact': 'bookoo'},
      });
      expect(matcher.evaluate(nameComplete: true), PluginBleMatch.noMatch);
      expect(
        matcher.evaluate(nameComplete: false),
        PluginBleMatch.indeterminate,
      );
    },
  );

  test(
    'normalizes Bluetooth UUID widths without accepting malformed input',
    () {
      for (final value in [
        '0FFE',
        '00000ffe',
        '00000FFE-0000-1000-8000-00805F9B34FB',
      ]) {
        expect(
          normalizePluginBleUuid(value),
          '00000ffe-0000-1000-8000-00805f9b34fb',
        );
      }
      for (final value in [
        '',
        'fff',
        '0x0ffe',
        ' 0ffe',
        '0ffe ',
        '00000ffe00001000800000805f9b34fb',
      ]) {
        expect(() => normalizePluginBleUuid(value), throwsFormatException);
      }
    },
  );

  test('rejects unconstrained, malformed and unknown matcher predicates', () {
    for (final json in <Object?>[
      null,
      'bookoo',
      {},
      {'rssi': -80},
      {'name': {}},
      {
        'name': {'exact': ''},
      },
      {
        'name': {'exact': 'bookoo', 'prefix': 'b'},
      },
      {
        'name': {'regex': '.*'},
      },
      {'serviceUuids': []},
      {
        'serviceUuids': ['nope'],
      },
      {
        'serviceUuids': [123],
      },
      {'serviceUuids': '0ffe'},
    ]) {
      expect(
        () => PluginBleMatcher.fromJson(json),
        throwsFormatException,
        reason: '$json',
      );
    }
  });

  test('case insensitive names are not trimmed', () {
    for (final predicate in ['exact', 'prefix', 'contains']) {
      final matcher = PluginBleMatcher.fromJson({
        'name': {predicate: 'BoOkOo'},
      });
      expect(matcher.evaluate(name: 'BOOKOO'), PluginBleMatch.match);
      expect(matcher.evaluate(name: 'different'), PluginBleMatch.noMatch);
      expect(matcher.evaluate(), PluginBleMatch.indeterminate);
    }
    final exact = PluginBleMatcher.fromJson({
      'name': {'exact': 'bookoo'},
    });
    expect(exact.evaluate(name: ' bookoo'), PluginBleMatch.noMatch);
    expect(exact.evaluate(name: ''), PluginBleMatch.noMatch);
  });

  test('AND preserves unknown evidence but proven false wins', () {
    final matcher = PluginBleMatcher.fromJson({
      'name': {'prefix': 'bookoo'},
      'serviceUuids': ['0ffe', '180f'],
    });
    expect(matcher.evaluate(name: 'bookoo'), PluginBleMatch.indeterminate);
    expect(
      matcher.evaluate(serviceUuids: ['180f']),
      PluginBleMatch.indeterminate,
    );
    expect(matcher.evaluate(name: 'other'), PluginBleMatch.noMatch);
    expect(
      matcher.evaluate(name: 'bookoo', serviceUuids: []),
      PluginBleMatch.noMatch,
    );
    expect(
      matcher.evaluate(name: 'bookoo', serviceUuids: ['180f']),
      PluginBleMatch.match,
    );
    expect(
      matcher.evaluate(
        name: 'bookoo',
        serviceUuids: ['1810'],
        servicesComplete: false,
      ),
      PluginBleMatch.indeterminate,
    );
    expect(
      matcher.evaluate(
        name: 'bookoo',
        serviceUuids: ['180f'],
        servicesComplete: false,
      ),
      PluginBleMatch.match,
    );
  });

  test('service-only matching accepts nameless advertisements', () {
    final matcher = PluginBleMatcher.fromJson({
      'serviceUuids': ['0ffe'],
    });
    expect(matcher.evaluate(serviceUuids: ['00000ffe']), PluginBleMatch.match);
    expect(matcher.evaluate(), PluginBleMatch.indeterminate);
  });

  group('name predicate list', () {
    Map<String, String> predicate(String mode, String value) => {mode: value};

    test('matches when any entry matches, across operators', () {
      final matcher = PluginBleMatcher.fromJson({
        'name': [
          predicate('prefix', 'lunar'),
          predicate('exact', 'PEARL'),
          predicate('contains', 'pyxis'),
        ],
      });
      expect(matcher.evaluate(name: 'LUNAR-123'), PluginBleMatch.match);
      expect(matcher.evaluate(name: 'pearl'), PluginBleMatch.match);
      expect(matcher.evaluate(name: 'Acaia PYXIS 2'), PluginBleMatch.match);
      expect(matcher.evaluate(name: 'PEARL S'), PluginBleMatch.noMatch);
      expect(matcher.evaluate(name: ' lunar'), PluginBleMatch.noMatch);
      expect(matcher.evaluate(name: 'Bookoo'), PluginBleMatch.noMatch);
      expect(matcher.evaluate(name: ''), PluginBleMatch.noMatch);
    });

    test('keeps unavailable and complete-absent name evidence', () {
      final matcher = PluginBleMatcher.fromJson({
        'name': [predicate('prefix', 'lunar'), predicate('prefix', 'pearl')],
      });
      expect(matcher.evaluate(), PluginBleMatch.indeterminate);
      expect(matcher.evaluate(nameComplete: true), PluginBleMatch.noMatch);
    });

    test('combines with service UUIDs using AND', () {
      final matcher = PluginBleMatcher.fromJson({
        'name': [predicate('prefix', 'lunar'), predicate('prefix', 'pearl')],
        'serviceUuids': ['1820'],
      });
      expect(
        matcher.evaluate(name: 'PEARL', serviceUuids: ['1820']),
        PluginBleMatch.match,
      );
      expect(
        matcher.evaluate(name: 'Bookoo', serviceUuids: ['1820']),
        PluginBleMatch.noMatch,
      );
      expect(
        matcher.evaluate(name: 'PEARL', serviceUuids: ['180f']),
        PluginBleMatch.noMatch,
      );
      expect(
        matcher.evaluate(
          name: 'PEARL',
          serviceUuids: ['180f'],
          servicesComplete: false,
        ),
        PluginBleMatch.indeterminate,
      );
      expect(matcher.evaluate(name: 'LUNAR'), PluginBleMatch.indeterminate);
      expect(
        matcher.evaluate(serviceUuids: ['1820']),
        PluginBleMatch.indeterminate,
      );
    });

    test('accepts 64 entries of up to 248 characters', () {
      final value = 'a' * 248;
      final matcher = PluginBleMatcher.fromJson({
        'name': [
          for (var i = 0; i < 63; i++) predicate('exact', 'model $i'),
          predicate('exact', value),
        ],
      });
      expect(matcher.evaluate(name: 'MODEL 62'), PluginBleMatch.match);
      expect(matcher.evaluate(name: value), PluginBleMatch.match);
    });

    test('rejects the whole matcher when the list or any entry is invalid', () {
      final valid = predicate('prefix', 'lunar');
      for (final name in <Object?>[
        [],
        [for (var i = 0; i < 65; i++) predicate('exact', 'model $i')],
        [<String, String>{}],
        [predicate('regex', '.*')],
        [predicate('exact', '')],
        [predicate('exact', 'a' * 249)],
        [
          {'exact': 'lunar', 'prefix': 'l'},
        ],
        [
          {'exact': 7},
        ],
        ['lunar'],
        [null],
        [
          [valid],
        ],
        [valid, predicate('regex', 'pearl')],
        [valid, ''],
      ]) {
        expect(
          () => PluginBleMatcher.fromJson({'name': name}),
          throwsFormatException,
          reason: '$name',
        );
      }
    });

    test('serializes each declared form unchanged', () {
      for (final name in <Object>[
        predicate('prefix', 'lunar'),
        [predicate('prefix', 'lunar')],
        [predicate('prefix', 'lunar'), predicate('exact', 'PEARL')],
      ]) {
        final json = {
          'name': name,
          'serviceUuids': ['00001820-0000-1000-8000-00805f9b34fb'],
        };
        final matcher = PluginBleMatcher.fromJson(json);
        expect(matcher.toJson(), json);
        expect(PluginBleMatcher.fromJson(matcher.toJson()).toJson(), json);
      }
    });

    test('a driver declaration round-trips a name list', () {
      final driver = PluginDriverDeclaration.fromJson({
        'id': 'acaia',
        'type': 'scale',
        'capabilities': ['tare'],
        'ble': {
          'match': {
            'name': [
              predicate('prefix', 'lunar'),
              predicate('prefix', 'pearl'),
            ],
          },
        },
      });
      expect(driver.ble!.evaluate(name: 'PEARLS-1'), PluginBleMatch.match);
      expect(
        PluginDriverDeclaration.fromJson(driver.toJson()).toJson(),
        driver.toJson(),
      );
    });
  });

  test('BLE permission remains separate from a driver declaration', () {
    expect(PluginPermissions.fromString('transport.ble'), isNotNull);
    final driver = PluginDriverDeclaration.fromJson({
      'id': 'bookoo',
      'type': 'scale',
      'capabilities': ['battery', 'tare', 'timerControl', 'disconnectToSleep'],
      'ble': {
        'match': {
          'name': {'contains': 'bookoo'},
        },
      },
    });
    expect(driver.type.name, 'scale');
    expect(driver.ble!.evaluate(name: 'BOOKOO Mini'), PluginBleMatch.match);
    expect(
      PluginDriverDeclaration.fromJson(driver.toJson()).toJson(),
      driver.toJson(),
    );
  });

  test('Grinder capabilities parse independently from Scale capabilities', () {
    final driver = PluginDriverDeclaration.fromJson({
      'id': 'grinder',
      'type': 'grinder',
      'capabilities': ['startStop', 'grindSetting', 'rpmControl'],
    });

    expect(driver.type, PluginDriverType.grinder);
    expect(driver.capabilities, isEmpty);
    expect(driver.grinderCapabilities, PluginGrinderCapability.values.toSet());
    expect(
      PluginDriverDeclaration.fromJson(driver.toJson()).toJson(),
      driver.toJson(),
    );

    expect(
      () => PluginDriverDeclaration.fromJson({
        'id': 'grinder',
        'type': 'grinder',
        'capabilities': ['tare'],
      }),
      throwsFormatException,
    );
  });

  test('validates Scale capabilities and one BLE declaration policy', () {
    for (final capabilities in [
      ['unknown'],
      ['tare', 'tare'],
      ['displayControl', 'disconnectToSleep'],
      'tare',
    ]) {
      expect(
        () => PluginDriverDeclaration.fromJson({
          'id': 'scale',
          'type': 'scale',
          'capabilities': capabilities,
        }),
        throwsFormatException,
      );
    }
    expect(
      () => PluginDriverDeclaration.fromJson({
        'id': 'sensor',
        'type': 'sensor',
        'capabilities': ['tare'],
      }),
      throwsFormatException,
    );
    expect(
      () => parsePluginDrivers([
        for (final id in ['one', 'two'])
          {
            'id': id,
            'type': 'sensor',
            'ble': {
              'match': {
                'name': {'exact': id},
              },
            },
          },
      ]),
      throwsFormatException,
    );
    expect(
      parsePluginDrivers([
        {'id': 'scale', 'type': 'scale'},
        {'id': 'sensor', 'type': 'sensor'},
      ]),
      hasLength(2),
    );
  });
}
