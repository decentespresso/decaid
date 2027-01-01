import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

void main() {
  Map<String, dynamic> manifestWith({
    Map<String, dynamic>? settings,
    dynamic credentialScope,
  }) => <String, dynamic>{
    'id': 'test.plugin',
    'name': 'Test Plugin',
    'author': 'Test',
    'description': 'Test',
    'version': '1.0.0',
    'apiVersion': 1,
    'permissions': <String>[],
    'settings':
        settings ??
        <String, dynamic>{
          'ServerUrl': {'type': 'string', 'default': 'https://example.com'},
          'Password': {'type': 'string', 'secure': true},
          'Enabled': {'type': 'boolean'},
        },
    'credentialScope': ?credentialScope,
    'api': <dynamic>[],
  };

  test('accepts an ordinary string setting as credentialScope', () {
    final manifest = PluginManifest.fromJson(
      manifestWith(credentialScope: 'ServerUrl'),
    );

    expect(manifest.credentialScope, 'ServerUrl');
    expect(manifest.toJson()['credentialScope'], 'ServerUrl');
  });

  test('allows an absent credentialScope', () {
    final manifest = PluginManifest.fromJson(manifestWith());

    expect(manifest.credentialScope, isNull);
    expect(manifest.toJson().containsKey('credentialScope'), isFalse);
  });

  test('rejects non-string or empty credentialScope values', () {
    for (final value in <dynamic>[
      123,
      true,
      <String>['ServerUrl'],
      '',
      ' ',
    ]) {
      expect(
        () => PluginManifest.fromJson(manifestWith(credentialScope: value)),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('credentialScope'),
          ),
        ),
        reason: '$value',
      );
    }
  });

  test('rejects unknown, non-string and secure credentialScope keys', () {
    for (final key in ['Missing', 'Password', 'Enabled']) {
      expect(
        () => PluginManifest.fromJson(manifestWith(credentialScope: key)),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            allOf(contains('credentialScope'), contains(key)),
          ),
        ),
        reason: key,
      );
    }

    expect(
      () => PluginManifest.fromJson(
        manifestWith(
          settings: {
            'ServerUrl': {'type': 'string', 'secure': true},
          },
          credentialScope: 'ServerUrl',
        ),
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          allOf(contains('credentialScope'), contains('ordinary string')),
        ),
      ),
    );
  });
}
