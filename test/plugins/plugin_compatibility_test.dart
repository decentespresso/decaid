import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_package.dart';

void main() {
  group('plugin minimum host version matrix', () {
    for (final scenario
        in <
          ({
            String host,
            String? required,
            bool compatible,
            bool developmentBypass,
          })
        >[
          (
            host: '0.9.5',
            required: '0.9.6',
            compatible: false,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-beta.1',
            required: '0.9.6',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-rc.1',
            required: '0.9.6',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-beta.1',
            required: '0.9.6-beta.2',
            compatible: false,
            developmentBypass: false,
          ),
          (
            host: '0.9.6',
            required: '0.9.6-beta.2',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.7',
            required: '0.9.6',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-alpha.1',
            required: '0.9.6',
            compatible: false,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-rc.1',
            required: '0.9.6-beta.2',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-beta.1',
            required: '0.9.6-rc.1',
            compatible: false,
            developmentBypass: false,
          ),
          (
            host: '0.9.7-beta.1',
            required: '0.9.6',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-beta.1',
            required: '0.9.5',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6+7',
            required: '0.9.6+1',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6+1',
            required: '0.9.6+7',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-beta.2+1',
            required: '0.9.6-beta.2+7',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6-beta.1+7',
            required: '0.9.6',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.9.6',
            required: '0.9.6-beta.2+1',
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.0.0-dev',
            required: '0.9.6',
            compatible: true,
            developmentBypass: true,
          ),
          (
            host: '0.0.0-dev.1',
            required: '0.9.6',
            compatible: false,
            developmentBypass: false,
          ),
          (
            host: '0.0.0-dev+local',
            required: '0.9.6',
            compatible: false,
            developmentBypass: false,
          ),
          (
            host: '0.9.5',
            required: null,
            compatible: true,
            developmentBypass: false,
          ),
          (
            host: '0.0.0-dev',
            required: null,
            compatible: true,
            developmentBypass: false,
          ),
        ]) {
      test('host ${scenario.host} requires ${scenario.required}', () {
        final result = evaluatePluginCompatibility(
          hostVersion: scenario.host,
          minDecaidVersion: scenario.required,
        );

        expect(result.compatible, scenario.compatible);
        expect(result.developmentBypass, scenario.developmentBypass);
        if (scenario.compatible) {
          expect(result.message, isNull);
        } else {
          expect(
            result.message,
            'This plugin requires Decaid ${scenario.required} or later. '
            'You are running ${scenario.host}.',
          );
        }
      });
    }

    for (final malformed in [
      '',
      '0.9',
      'v0.9.6',
      '0.9.6.1',
      ' 0.9.6',
      '0.9.6-',
      '0.9.6+',
      'latest',
      '0.9.6-beta..1',
    ]) {
      test('malformed minimum "$malformed" is rejected', () {
        expect(
          () => evaluatePluginCompatibility(
            hostVersion: '0.9.6',
            minDecaidVersion: malformed,
          ),
          throwsFormatException,
        );
        expect(
          () => evaluatePluginCompatibility(
            hostVersion: '0.0.0-dev',
            minDecaidVersion: malformed,
          ),
          throwsFormatException,
        );
      });
    }

    test('development bypass warns and only applies to the exact sentinel', () {
      final records = <LogRecord>[];
      final subscription = Logger('PluginCompatibility').onRecord
          .listen(records.add);
      addTearDown(subscription.cancel);

      final result = evaluatePluginCompatibility(
        hostVersion: '0.0.0-dev',
        minDecaidVersion: '0.9.6',
        pluginId: 'demo.reaplugin',
      );

      expect(result.developmentBypass, isTrue);
      expect(result.warning, isNotNull);
      expect(
        records.any(
          (record) =>
              record.level >= Level.WARNING &&
              record.message.contains('0.0.0-dev') &&
              record.message.contains('0.9.6'),
        ),
        isTrue,
      );

      records.clear();
      final withoutRequirement = evaluatePluginCompatibility(
        hostVersion: '0.0.0-dev',
      );
      expect(withoutRequirement.developmentBypass, isFalse);
      expect(records, isEmpty);
    });
  });

  group('manifest minimum version field', () {
    Map<String, dynamic> manifestJson({Object? minDecaidVersion}) => {
      'id': 'demo.reaplugin',
      'author': 'Test',
      'name': 'Demo',
      'description': 'Demo plugin',
      'version': '1.0.0',
      'apiVersion': 1,
      'permissions': ['log'],
      'minDecaidVersion': ?minDecaidVersion,
      'settings': <String, dynamic>{},
      'api': <Object>[],
    };

    test('absent minimum parses and round-trips unchanged', () {
      final manifest = PluginManifest.fromJson(manifestJson());

      expect(manifest.minDecaidVersion, isNull);
      expect(manifest.toJson().containsKey('minDecaidVersion'), isFalse);
    });

    test('valid minimum is retained and serialized', () {
      final manifest = PluginManifest.fromJson(
        manifestJson(minDecaidVersion: '0.9.6'),
      );

      expect(manifest.minDecaidVersion, '0.9.6');
      expect(manifest.toJson()['minDecaidVersion'], '0.9.6');
    });

    for (final malformed in <Object>['', '0.9', 'v0.9.6', 'latest', 10]) {
      test('malformed minimum $malformed is rejected by manifest parsing', () {
        expect(
          () => PluginManifest.fromJson(
            manifestJson(minDecaidVersion: malformed),
          ),
          throwsFormatException,
        );
      });
    }

    test('non-string minimum is rejected by the header reader', () {
      expect(
        () => readPluginMinDecaidVersion(manifestJson(minDecaidVersion: 10)),
        throwsFormatException,
      );
      expect(
        () => readPluginMinDecaidVersion({
          ...manifestJson(),
          'minDecaidVersion': null,
        }),
        throwsFormatException,
      );
    });
  });

  group('plugin package boundary', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('plugin_compatibility');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    Directory writePlugin(Map<String, dynamic> manifest) {
      final dir = Directory('${tempDir.path}/staged')..createSync();
      File('${dir.path}/manifest.json').writeAsStringSync(jsonEncode(manifest));
      File('${dir.path}/plugin.js').writeAsStringSync('function f() {}');
      return dir;
    }

    Map<String, dynamic> manifestJson({
      String? minDecaidVersion,
      List<String> permissions = const ['log'],
    }) => {
      'id': 'pkg.reaplugin',
      'author': 'Test',
      'name': 'Test plugin',
      'description': 'Test plugin',
      'version': '1.0.0',
      'apiVersion': 1,
      'permissions': permissions,
      'minDecaidVersion': ?minDecaidVersion,
      'settings': <String, dynamic>{},
      'api': <Object>[],
    };

    test('existing package without minimum resolves unchanged', () {
      final package = resolvePluginPackage(
        writePlugin(manifestJson()),
        hostVersion: '0.9.5',
      );

      expect(package.manifest.minDecaidVersion, isNull);
      expect(package.manifest.id, 'pkg.reaplugin');
    });

    test('compatible minimum resolves', () {
      final package = resolvePluginPackage(
        writePlugin(manifestJson(minDecaidVersion: '0.9.6')),
        hostVersion: '0.9.6',
      );

      expect(package.manifest.minDecaidVersion, '0.9.6');
    });

    test('incompatible candidate is rejected with an actionable error', () {
      final dir = writePlugin(manifestJson(minDecaidVersion: '0.9.6'));

      expect(
        () => resolvePluginPackage(dir, hostVersion: '0.9.5'),
        throwsA(
          isA<PluginIncompatibleException>()
              .having((e) => e.pluginId, 'pluginId', 'pkg.reaplugin')
              .having((e) => e.minDecaidVersion, 'minDecaidVersion', '0.9.6')
              .having((e) => e.hostVersion, 'hostVersion', '0.9.5')
              .having(
                (e) => e.message,
                'message',
                'This plugin requires Decaid 0.9.6 or later. '
                    'You are running 0.9.5.',
              ),
        ),
      );
    });

    test('malformed minimum is rejected as an invalid manifest', () {
      final dir = writePlugin(manifestJson(minDecaidVersion: '0.9'));

      expect(
        () => resolvePluginPackage(dir, hostVersion: '0.9.6'),
        throwsA(
          isA<PluginPackageException>().having(
            (e) => e.message,
            'message',
            'The plugin manifest is invalid. Check the package and try again.',
          ),
        ),
      );
    });

    test('compatibility is evaluated before unsupported manifest features', () {
      final dir = writePlugin(
        manifestJson(
          minDecaidVersion: '0.9.6',
          permissions: ['log', 'future.feature'],
        ),
      );

      expect(
        () => resolvePluginPackage(dir, hostVersion: '0.9.5'),
        throwsA(isA<PluginIncompatibleException>()),
      );
      expect(
        () => resolvePluginPackage(dir, hostVersion: '0.9.6'),
        throwsA(isA<PluginPackageException>()),
      );
    });

    test('development host bypasses compatible syntax with a warning', () {
      final records = <LogRecord>[];
      final subscription = Logger('PluginCompatibility').onRecord
          .listen(records.add);
      addTearDown(subscription.cancel);

      final package = resolvePluginPackage(
        writePlugin(manifestJson(minDecaidVersion: '0.9.6')),
        hostVersion: '0.0.0-dev',
      );

      expect(package.manifest.minDecaidVersion, '0.9.6');
      expect(records.any((record) => record.level >= Level.WARNING), isTrue);
    });
  });
}
