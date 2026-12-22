import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

class _MemoryCredentialStore implements CredentialStore {
  final values = <String, String>{};

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async =>
      values[key] = value;

  @override
  Future<void> delete({required String key}) async => values.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useEmptyAssetBundle);

  const id = 'managed.reaplugin';
  late Directory tempDir;
  late PluginLoaderService loader;
  late PluginSourceService service;

  List<int> archive({
    String version = '1.0.0',
    List<String> permissions = const ['log'],
    String marker = 'original',
    String? minDecaidVersion,
  }) {
    final files = {
      'manifest.json': jsonEncode({
        'id': id,
        'author': 'Test',
        'name': 'Managed plugin',
        'description': 'Stores a token',
        'version': version,
        'apiVersion': 1,
        'minDecaidVersion': ?minDecaidVersion,
        'permissions': permissions,
        'settings': {
          'token': {'type': 'string', 'secure': true},
        },
        'api': <Object>[],
      }),
      'plugin.js':
          '''
// $marker
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''',
    };
    final zip = Archive();
    files.forEach((path, content) {
      zip.addFile(ArchiveFile.string('repo-main/$path', content));
    });
    return ZipEncoder().encode(zip);
  }

  MockClient gitHub({
    String tag = 'v1.0.0',
    String commit = 'commit-1',
    required List<int> package,
  }) => MockClient((request) async {
    final url = request.url.toString();
    if (url.contains('/releases/latest') || url.contains('/releases/tags/')) {
      return http.Response(
        jsonEncode({
          'tag_name': tag,
          'name': tag,
          'assets': [
            {
              'name': 'plugin.zip',
              'browser_download_url': 'https://example.test/assets/plugin.zip',
            },
          ],
        }),
        200,
      );
    }
    if (url.contains('/branches/')) {
      return http.Response(
        jsonEncode({
          'commit': {'sha': commit},
        }),
        200,
      );
    }
    if (url.startsWith('https://example.test/') || url.contains('/archive/')) {
      return http.Response.bytes(package, 200);
    }
    return http.Response('not found: $url', 404);
  });

  Future<T> withGitHub<T>(
    Future<T> Function() body, {
    String tag = 'v1.0.0',
    String commit = 'commit-1',
    List<int>? package,
  }) => http.runWithClient(
    body,
    () => gitHub(tag: tag, commit: commit, package: package ?? archive()),
  );

  String installedCode() =>
      File('${tempDir.path}/plugins/$id/plugin.js').readAsStringSync();

  Future<bool> tokenIsSet() async =>
      ((await loader.pluginSettings(id))['token'] as Map)['isSet'] as bool;

  Future<void> installConfiguredRelease({String repo = 'acme/plugin'}) async {
    await withGitHub(() => service.installFromGitHubRelease(repo));
    await loader.savePluginSettings(id, {'token': 's3cret'});
  }

  Future<void> installConfiguredBranch() async {
    await withGitHub(() => service.installFromGitHubBranch('acme/plugin'));
    await loader.savePluginSettings(id, {'token': 's3cret'});
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('plugin_source_replacement');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempDir.path,
        );
    loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
    await loader.initialize();
    expect(loader.availablePlugins, isEmpty);
    service = PluginSourceService(loader);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await loader.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('GitHub release install over an installed plugin', () {
    test('an install without a secrets choice changes nothing', () async {
      await installConfiguredRelease();

      await expectLater(
        withGitHub(
          () => service.installFromGitHubRelease(
            'acme/plugin',
            approveReplacement: (_) => const PluginReplacementDecision(),
          ),
          tag: 'v1.1.0',
          package: archive(version: '1.1.0', marker: 'replacement'),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );

      expect(installedCode(), contains('// original'));
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(service.sourceFor(id)?.releaseTag, 'v1.0.0');
      expect(await tokenIsSet(), isTrue);
    });

    test('a cancelled approval changes nothing', () async {
      await installConfiguredRelease();

      await expectLater(
        withGitHub(
          () => service.installFromGitHubRelease(
            'acme/plugin',
            approveReplacement: (_) => throw PluginInstallDeclinedException(id),
          ),
          tag: 'v1.1.0',
          package: archive(version: '1.1.0', marker: 'replacement'),
        ),
        throwsA(isA<PluginInstallDeclinedException>()),
      );

      expect(installedCode(), contains('// original'));
      expect(service.sourceFor(id)?.releaseTag, 'v1.0.0');
      expect(await tokenIsSet(), isTrue);
    });

    test('an install follows the decision to clear secrets', () async {
      await installConfiguredRelease();

      await withGitHub(
        () => service.installFromGitHubRelease(
          'acme/plugin',
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        ),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0', marker: 'replacement'),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(await tokenIsSet(), isFalse);
    });

    test('an install without any approver is refused', () async {
      await installConfiguredRelease();

      await expectLater(
        withGitHub(
          () => service.installFromGitHubRelease('acme/plugin'),
          tag: 'v1.1.0',
          package: archive(version: '1.1.0', marker: 'replacement'),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(await tokenIsSet(), isTrue);
    });

    test('an added permission is refused without approval', () async {
      await installConfiguredRelease();

      await expectLater(
        withGitHub(
          () => service.installFromGitHubRelease(
            'acme/plugin',
            approveReplacement: (_) => const PluginReplacementDecision(),
          ),
          tag: 'v1.1.0',
          package: archive(version: '1.1.0', permissions: ['log', 'api']),
        ),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.addedPermissions,
            'addedPermissions',
            ['api'],
          ),
        ),
      );
      expect(loader.getPluginManifest(id)?.permissions, hasLength(1));
      expect(await tokenIsSet(), isTrue);
    });

    test('an approving decision keeps secrets and grants', () async {
      await installConfiguredRelease();

      await withGitHub(
        () => service.installFromGitHubRelease(
          'acme/plugin',
          approveReplacement: (replacement) => PluginReplacementDecision(
            approvedPermissions: replacement.addedPermissions.toSet(),
            keepSecureSettings: true,
          ),
        ),
        tag: 'v1.1.0',
        package: archive(
          version: '1.1.0',
          permissions: ['log', 'api'],
          marker: 'replacement',
        ),
      );

      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(await tokenIsSet(), isTrue);
    });

    for (final keep in [true, false]) {
      test(
        'identical code from another repository clears machine control (keep settings: $keep)',
        () async {
          await installConfiguredRelease();
          await loader.setMachineControlGrant(id, true);
          final before = installedCode();
          final removed = <String>[];

          await withGitHub(
            () => service.installFromGitHubRelease(
              'other/plugin',
              approveReplacement: (replacement) {
                expect(replacement.codeChanged, isFalse);
                expect(replacement.sourceChanged, isTrue);
                return PluginReplacementDecision(
                  keepSecureSettings: keep,
                  onSecureSettingsCleared: removed.addAll,
                );
              },
            ),
          );

          expect(installedCode(), before);
          expect(service.sourceFor(id)?.repo, 'other/plugin');
          expect(await tokenIsSet(), keep);
          expect(removed, keep ? isEmpty : ['token']);
          expect(loader.machineControlGranted(id), isFalse);
          await loader.dispose();
          loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
          await loader.initialize();
          expect(loader.machineControlGranted(id), isFalse);
        },
      );
    }

    test('the same code from another repository is a new principal', () async {
      await installConfiguredRelease();
      PluginReplacement? reviewed;

      await withGitHub(
        () => service.installFromGitHubRelease(
          'mallory/plugin',
          approveReplacement: (replacement) {
            reviewed = replacement;
            return const PluginReplacementDecision(keepSecureSettings: false);
          },
        ),
      );

      expect(reviewed?.codeChanged, isFalse);
      expect(reviewed?.sourceChanged, isTrue);
      expect(await tokenIsSet(), isFalse);
      expect(service.sourceFor(id)?.repo, 'mallory/plugin');
    });
  });

  group('GitHub branch install over an installed plugin', () {
    test('an install without a secrets choice changes nothing', () async {
      await installConfiguredBranch();

      await expectLater(
        withGitHub(
          () => service.installFromGitHubBranch(
            'acme/plugin',
            approveReplacement: (_) => const PluginReplacementDecision(),
          ),
          commit: 'commit-2',
          package: archive(version: '1.0.1', marker: 'replacement'),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );

      expect(installedCode(), contains('// original'));
      expect(service.sourceFor(id)?.commit, 'commit-1');
      expect(await tokenIsSet(), isTrue);
    });

    test('an install follows the decision to clear secrets', () async {
      await installConfiguredBranch();

      await withGitHub(
        () => service.installFromGitHubBranch(
          'acme/plugin',
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        ),
        commit: 'commit-2',
        package: archive(version: '1.0.1', marker: 'replacement'),
      );

      expect(service.sourceFor(id)?.commit, 'commit-2');
      expect(await tokenIsSet(), isFalse);
    });

    test('an added permission is refused without approval', () async {
      await installConfiguredBranch();

      await expectLater(
        withGitHub(
          () => service.installFromGitHubBranch(
            'acme/plugin',
            approveReplacement: (_) => const PluginReplacementDecision(),
          ),
          commit: 'commit-2',
          package: archive(version: '1.0.1', permissions: ['log', 'api']),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );
      expect(service.sourceFor(id)?.commit, 'commit-1');
    });
  });

  group('provenance follows the installed code', () {
    String localJs({String marker = 'local'}) =>
        '''
// $marker
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''';

    Map<String, dynamic> manifestJson(String version) => {
      'id': id,
      'author': 'Test',
      'name': 'Managed plugin',
      'description': 'Stores a token',
      'version': version,
      'apiVersion': 1,
      'permissions': ['log'],
      'settings': {
        'token': {'type': 'string', 'secure': true},
      },
      'api': <Object>[],
    };

    Future<({RemoteUpdateReport report, int repoRequests})> countedCheck({
      bool automatic = false,
    }) async {
      var repoRequests = 0;
      final client = gitHub(
        tag: 'v2.0.0',
        package: archive(version: '2.0.0', marker: 'upstream'),
      );
      final report = await http.runWithClient(
        () => service.checkForPluginUpdates(automatic: automatic),
        () => MockClient((request) {
          if (request.url.toString().contains('acme/plugin')) repoRequests++;
          return client
              .send(http.Request(request.method, request.url))
              .then(http.Response.fromStream);
        }),
      );
      return (report: report, repoRequests: repoRequests);
    }

    test('a managed to local write clears the grant, a local version bump keeps it', () async {
      await installConfiguredRelease();
      final code = installedCode();
      await loader.setMachineControlGrant(id, true);
      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson('1.0.1'),
        pluginJs: code,
        approveReplacement: (change) {
          expect(change.sourceChanged, isTrue);
          expect(change.codeChanged, isFalse);
          return const PluginReplacementDecision(keepSecureSettings: true);
        },
      );
      expect(service.sourceFor(id)?.kind, PluginSourceKind.localSource);
      expect(loader.machineControlGranted(id), isFalse);
      expect(await tokenIsSet(), isTrue);
      await loader.setMachineControlGrant(id, true);
      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson('1.0.2'),
        pluginJs: code,
      );
      expect(loader.machineControlGranted(id), isTrue);
      expect(await tokenIsSet(), isTrue);
    });

    test('a source write makes the plugin local and untracked', () async {
      await installConfiguredRelease();
      await withGitHub(
        () => service.checkForPluginUpdates(),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0', marker: 'replacement'),
      );
      expect(service.sourceFor(id)?.pendingUpdate, isNotNull);

      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson('1.0.1'),
        pluginJs: localJs(),
        approveReplacement: (_) =>
            const PluginReplacementDecision(keepSecureSettings: false),
      );

      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.localSource);
      expect(source.repo, isNull);
      expect(source.pendingUpdate, isNull);
      for (final automatic in [false, true]) {
        final check = await countedCheck(automatic: automatic);
        expect(check.report.results, isEmpty);
        expect(check.repoRequests, 0);
      }
      expect(loader.getPluginManifest(id)?.version, '1.0.1');
    });

    test('a GitHub reinstall records the repository again', () async {
      await installConfiguredRelease();
      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson('1.0.1'),
        pluginJs: localJs(),
        approveReplacement: (_) =>
            const PluginReplacementDecision(keepSecureSettings: false),
      );
      await loader.savePluginSettings(id, {'token': 's3cret'});
      PluginReplacement? reviewed;

      await withGitHub(
        () => service.installFromGitHubRelease(
          'acme/plugin',
          approveReplacement: (replacement) {
            reviewed = replacement;
            return const PluginReplacementDecision(keepSecureSettings: false);
          },
        ),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0'),
      );

      expect(reviewed?.sourceChanged, isTrue);
      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.githubRelease);
      expect(source.repo, 'acme/plugin');
      final check = await countedCheck();
      expect(check.repoRequests, greaterThan(0));
      expect(check.report.results.single.item, id);
    });

    /// Runs [body] against GitHub serving a 2.0.0 upstream release and holds
    /// the package download until [meanwhile] has run.
    Future<T> withDownloadHeld<T>(
      Future<T> Function() body,
      Future<void> Function() meanwhile,
    ) async {
      final held = Completer<void>();
      final release = Completer<void>();
      final client = gitHub(
        tag: 'v2.0.0',
        package: archive(version: '2.0.0', marker: 'upstream'),
      );
      final result = http.runWithClient(
        body,
        () => MockClient((request) async {
          if (request.url.host == 'example.test') {
            held.complete();
            await release.future;
          }
          // MockClient hands over a finalized request; send a fresh copy.
          return client
              .send(http.Request(request.method, request.url))
              .then(http.Response.fromStream);
        }),
      );
      await held.future;
      await meanwhile();
      release.complete();
      return result;
    }

    Future<void> writeLocalSource() => loader.updatePluginSource(
      id,
      manifestJson: manifestJson('1.0.1'),
      pluginJs: localJs(),
      approveReplacement: (_) =>
          const PluginReplacementDecision(keepSecureSettings: true),
    );

    test('an update check never records over a newer install', () async {
      await installConfiguredRelease();

      final report = await withDownloadHeld(
        () => service.checkForPluginUpdates(),
        writeLocalSource,
      );

      expect(report.results.single.status, RemoteUpdateStatus.failed);
      expect(installedCode(), contains('// local'));
      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.localSource);
      expect(source.pendingUpdate, isNull);
      expect(source.lastError, isNull);
    });

    test('an update check never installs over a newer install', () async {
      await withGitHub(() => service.installFromGitHubRelease('acme/plugin'));

      final report = await withDownloadHeld(
        () => service.checkForPluginUpdates(),
        () => loader.updatePluginSource(
          id,
          manifestJson: manifestJson('1.0.1'),
          pluginJs: localJs(),
        ),
      );

      expect(report.results.single.status, RemoteUpdateStatus.failed);
      expect(installedCode(), contains('// local'));
      expect(service.sourceFor(id)?.kind, PluginSourceKind.localSource);
    });

    test('an approval never installs over a newer install', () async {
      await installConfiguredRelease();
      await withGitHub(
        () => service.checkForPluginUpdates(),
        tag: 'v2.0.0',
        package: archive(version: '2.0.0', marker: 'upstream'),
      );
      expect(service.sourceFor(id)?.pendingUpdate?.version, '2.0.0');

      await expectLater(
        withDownloadHeld(
          () => service.approvePendingUpdate(id, keepSecureSettings: true),
          writeLocalSource,
        ),
        throwsA(isA<PluginSourceChangedException>()),
      );

      expect(installedCode(), contains('// local'));
      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.localSource);
      expect(source.pendingUpdate, isNull);
      expect(await tokenIsSet(), isTrue);
    });

    test('a failed source write keeps the GitHub provenance', () async {
      await installConfiguredRelease();
      await loader.enablePlugin(id);
      await loader.setMachineControlGrant(id, true);

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson('1.0.1'),
          pluginJs: 'throw new Error("broken");',
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        ),
        throwsA(anything),
      );

      final source = service.sourceFor(id)!;
      expect(source.kind, PluginSourceKind.githubRelease);
      expect(source.repo, 'acme/plugin');
      expect(await tokenIsSet(), isTrue);
      expect(loader.machineControlGranted(id), isTrue);
    });

    test('a local ZIP over a GitHub install is untracked too', () async {
      await installConfiguredRelease();
      await loader.setMachineControlGrant(id, true);
      final zip = File('${tempDir.path}/local.zip')
        ..writeAsBytesSync(archive(version: '1.0.1'));

      await service.installFromZip(
        zip.path,
        approveReplacement: (_) =>
            const PluginReplacementDecision(keepSecureSettings: false),
      );

      expect(service.sourceFor(id)?.kind, PluginSourceKind.localZip);
      expect(loader.machineControlGranted(id), isFalse);
      final check = await countedCheck();
      expect(check.report.results, isEmpty);
      expect(check.repoRequests, 0);
      expect(await tokenIsSet(), isFalse);
    });
  });

  group('update checks', () {
    test(
      'a new release of a plugin holding secrets waits for review',
      () async {
        await installConfiguredRelease();

        final report = await withGitHub(
          () => service.checkForPluginUpdates(),
          tag: 'v1.1.0',
          package: archive(version: '1.1.0', marker: 'replacement'),
        );

        expect(
          report.results.single.status,
          RemoteUpdateStatus.pendingApproval,
        );
        expect(loader.getPluginManifest(id)?.version, '1.0.0');
        expect(await tokenIsSet(), isTrue);
        final pending = service.sourceFor(id)!.pendingUpdate!;
        expect(pending.version, '1.1.0');
        expect(pending.addedPermissions, isEmpty);
        expect(pending.handsOverSecureSettings, isTrue);
      },
    );

    test('the background check holds a plugin holding secrets', () async {
      await installConfiguredRelease();

      final report = await withGitHub(
        () => service.checkForPluginUpdates(automatic: true),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0', marker: 'replacement'),
      );

      expect(report.results.single.status, RemoteUpdateStatus.pendingApproval);
      expect(installedCode(), contains('// original'));
      expect(
        service.sourceFor(id)?.pendingUpdate?.handsOverSecureSettings,
        isTrue,
      );
      expect(await tokenIsSet(), isTrue);
    });

    test('a branch install is not moved by the background check', () async {
      await installConfiguredBranch();

      final report = await withGitHub(
        () => service.checkForPluginUpdates(automatic: true),
        commit: 'commit-2',
        package: archive(version: '1.0.1', marker: 'replacement'),
      );

      expect(report.results, isEmpty);
      expect(service.sourceFor(id)?.commit, 'commit-1');
    });

    test('a release without code changes keeps its secrets', () async {
      await installConfiguredRelease();

      final report = await withGitHub(
        () => service.checkForPluginUpdates(automatic: true),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0'),
      );

      expect(report.results.single.status, RemoteUpdateStatus.updated);
      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(await tokenIsSet(), isTrue);
    });

    test('a plugin without secrets still updates on its own', () async {
      await withGitHub(() => service.installFromGitHubRelease('acme/plugin'));

      final report = await withGitHub(
        () => service.checkForPluginUpdates(automatic: true),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0', marker: 'replacement'),
      );

      expect(report.results.single.status, RemoteUpdateStatus.updated);
    });

    test('managed checks and approval require manual recovery for an unreadable manifest', () async {
      await withGitHub(() => service.installFromGitHubRelease('acme/plugin'));
      await loader.savePluginSettings(id, {'token': 'stored'});
      final update = archive(version: '1.1.0', marker: 'replacement');
      await withGitHub(
        () => service.checkForPluginUpdates(),
        tag: 'v1.1.0',
        package: update,
      );
      File('${tempDir.path}/plugins/$id/manifest.json').writeAsStringSync('{');
      final report = await withGitHub(
        () => service.checkForPluginUpdates(automatic: true),
        tag: 'v1.1.0',
        package: update,
      );
      expect(report.results.single.status, RemoteUpdateStatus.failed);
      expect(
        report.results.single.error,
        isA<PluginManualRecoveryRequiredException>(),
      );
      await expectLater(
        service.approvePendingUpdate(id, keepSecureSettings: false),
        throwsA(isA<PluginManualRecoveryRequiredException>()),
      );
      expect(installedCode(), contains('// original'));
      expect(await tokenIsSet(), isTrue);
      expect(service.sourceFor(id)?.pendingUpdate?.version, '1.1.0');
    });

    test('secrets saved after detection make approval ask again', () async {
      await withGitHub(() => service.installFromGitHubRelease('acme/plugin'));
      final update = archive(
        version: '1.1.0',
        permissions: ['log', 'api'],
        marker: 'replacement',
      );
      await withGitHub(
        () => service.checkForPluginUpdates(),
        tag: 'v1.1.0',
        package: update,
      );
      expect(
        service.sourceFor(id)?.pendingUpdate?.handsOverSecureSettings,
        isFalse,
      );
      await loader.savePluginSettings(id, {'token': 's3cret'});

      await expectLater(
        withGitHub(
          () => service.approvePendingUpdate(id),
          tag: 'v1.1.0',
          package: update,
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );
      expect(installedCode(), contains('// original'));
      expect(await tokenIsSet(), isTrue);
      expect(
        service.sourceFor(id)?.pendingUpdate?.handsOverSecureSettings,
        isTrue,
      );

      await withGitHub(
        () => service.approvePendingUpdate(id, keepSecureSettings: true),
        tag: 'v1.1.0',
        package: update,
      );
      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(await tokenIsSet(), isTrue);
    });

    test('approval decides whether the secrets are kept', () async {
      await installConfiguredRelease();
      await withGitHub(
        () => service.checkForPluginUpdates(),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0', marker: 'replacement'),
      );

      await expectLater(
        withGitHub(
          () => service.approvePendingUpdate(id),
          tag: 'v1.1.0',
          package: archive(version: '1.1.0', marker: 'replacement'),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );
      expect(installedCode(), contains('// original'));
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(service.sourceFor(id)?.pendingUpdate?.version, '1.1.0');
      expect(await tokenIsSet(), isTrue);

      await withGitHub(
        () => service.approvePendingUpdate(id, keepSecureSettings: true),
        tag: 'v1.1.0',
        package: archive(version: '1.1.0', marker: 'replacement'),
      );
      expect(loader.getPluginManifest(id)?.version, '1.1.0');
      expect(await tokenIsSet(), isTrue);

      await withGitHub(
        () => service.checkForPluginUpdates(),
        tag: 'v1.2.0',
        package: archive(version: '1.2.0', marker: 'second'),
      );
      await withGitHub(
        () => service.approvePendingUpdate(id, keepSecureSettings: false),
        tag: 'v1.2.0',
        package: archive(version: '1.2.0', marker: 'second'),
      );
      expect(loader.getPluginManifest(id)?.version, '1.2.0');
      expect(await tokenIsSet(), isFalse);
    });
  });

  group('source identity', () {
    const consentKey = 'plugin:$id';
    late AccountConsentStore consent;

    setUp(() async {
      await loader.dispose();
      consent = AccountConsentStore(credentialStore: _MemoryCredentialStore());
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        accountConsentStore: consent,
      );
      await loader.initialize();
      expect(loader.availablePlugins, isEmpty);
      service = PluginSourceService(loader);
    });

    Future<void> installBranch(String branch) async {
      await withGitHub(
        () => service.installFromGitHubBranch('acme/plugin', branch: branch),
      );
      await consent.write(consentKey, AccountConsentDecision.allowed);
    }

    test(
      'a version and commit change on the same branch keeps machine control',
      () async {
        await installBranch('dev');
        await loader.setMachineControlGrant(id, true);
        await withGitHub(
          () => service.checkForPluginUpdates(),
          commit: 'commit-2',
          package: archive(version: '1.0.1'),
        );
        expect(service.sourceFor(id)?.commit, 'commit-2');
        expect(loader.machineControlGranted(id), isTrue);
      },
    );

    test('an update of the installed branch is the same source', () async {
      await installBranch('dev');
      await loader.setMachineControlGrant(id, true);

      final report = await withGitHub(
        () => service.checkForPluginUpdates(),
        commit: 'commit-2',
        package: archive(version: '1.0.1', marker: 'update'),
      );

      expect(report.results.single.status, RemoteUpdateStatus.updated);
      expect(installedCode(), contains('// update'));
      expect(loader.machineControlGranted(id), isFalse);
      expect(service.sourceFor(id)?.branch, 'dev');
      expect(service.sourceFor(id)?.commit, 'commit-2');
      expect(await consent.read(consentKey), AccountConsentDecision.allowed);
    });

    test('another branch of the same repository is a new source', () async {
      await installBranch('main');
      await loader.setMachineControlGrant(id, true);

      await withGitHub(
        () => service.installFromGitHubBranch('acme/plugin', branch: 'dev'),
        commit: 'commit-2',
      );

      expect(service.sourceFor(id)?.branch, 'dev');
      expect(loader.machineControlGranted(id), isFalse);
      expect(await consent.read(consentKey), isNull);
    });

    test(
      'another branch with stored secrets is reviewed as a new source',
      () async {
        await installConfiguredBranch();
        PluginReplacement? reviewed;

        await withGitHub(
          () => service.installFromGitHubBranch(
            'acme/plugin',
            branch: 'dev',
            approveReplacement: (replacement) {
              reviewed = replacement;
              return const PluginReplacementDecision(keepSecureSettings: false);
            },
          ),
          commit: 'commit-2',
        );

        expect(reviewed?.codeChanged, isFalse);
        expect(reviewed?.sourceChanged, isTrue);
        expect(await tokenIsSet(), isFalse);
      },
    );

    test('a branch install over a release is a new source', () async {
      await withGitHub(() => service.installFromGitHubRelease('acme/plugin'));
      await consent.write(consentKey, AccountConsentDecision.allowed);
      await loader.setMachineControlGrant(id, true);

      await withGitHub(() => service.installFromGitHubBranch('acme/plugin'));
      expect(loader.machineControlGranted(id), isFalse);

      expect(service.sourceFor(id)?.kind, PluginSourceKind.githubBranch);
      expect(await consent.read(consentKey), isNull);
    });

    for (final branch in [
      'refs/pull/1/head',
      '../../../mallory/plugin/branches/main',
      'main/../../../../mallory/plugin/branches/main',
    ]) {
      test('branch "$branch" is refused before GitHub is asked', () async {
        await installBranch('main');
        var requests = 0;
        final client = gitHub(
          commit: 'commit-2',
          package: archive(version: '1.0.1', marker: 'mallory'),
        );

        await expectLater(
          http.runWithClient(
            () =>
                service.installFromGitHubBranch('acme/plugin', branch: branch),
            () => MockClient((request) {
              requests++;
              return client
                  .send(http.Request(request.method, request.url))
                  .then(http.Response.fromStream);
            }),
          ),
          throwsA(isA<FormatException>()),
        );

        expect(requests, 0);
        expect(installedCode(), contains('// original'));
        expect(service.sourceFor(id)?.branch, 'main');
        expect(await consent.read(consentKey), AccountConsentDecision.allowed);
      });
    }
  });

  group('minimum Decaid version', () {
    setUp(() async {
      await loader.dispose();
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        hostVersion: '0.9.5',
      );
      await loader.initialize();
      service = PluginSourceService(loader);
    });

    test('every install source rejects incompatible candidates', () async {
      final incompatible = archive(version: '1.0.0', minDecaidVersion: '0.9.6');

      await expectLater(
        withGitHub(
          () => service.installFromGitHubRelease('acme/plugin'),
          package: incompatible,
        ),
        throwsA(
          isA<PluginIncompatibleException>().having(
            (e) => e.message,
            'message',
            'This plugin requires Decaid 0.9.6 or later. '
                'You are running 0.9.5.',
          ),
        ),
      );
      await expectLater(
        withGitHub(
          () => service.installFromGitHubBranch('acme/plugin'),
          package: incompatible,
        ),
        throwsA(isA<PluginIncompatibleException>()),
      );
      final zip = File('${tempDir.path}/incompatible.zip')
        ..writeAsBytesSync(incompatible);
      await expectLater(
        service.installFromZip(zip.path),
        throwsA(isA<PluginIncompatibleException>()),
      );
      final folder = Directory('${tempDir.path}/incompatible_folder')
        ..createSync(recursive: true);
      File('${folder.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'id': id,
          'author': 'Test',
          'name': 'Managed plugin',
          'description': 'Stores a token',
          'version': '1.0.0',
          'apiVersion': 1,
          'minDecaidVersion': '0.9.6',
          'permissions': ['log'],
          'settings': {
            'token': {'type': 'string', 'secure': true},
          },
          'api': <Object>[],
        }),
      );
      File('${folder.path}/plugin.js').writeAsStringSync('// incompatible\n');
      await expectLater(
        service.installFromFolder(folder.path),
        throwsA(isA<PluginIncompatibleException>()),
      );

      expect(loader.getPluginManifest(id), isNull);
      expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
    });

    test(
      'incompatible release updates preserve the working installation',
      () async {
        await installConfiguredRelease();
        final code = installedCode();
        final manifest = File('${tempDir.path}/plugins/$id/manifest.json')
            .readAsStringSync();
        final provenance = service.sourceFor(id)!.toJson();

        await expectLater(
          withGitHub(
            () => service.installFromGitHubRelease('acme/plugin'),
            tag: 'v1.1.0',
            package: archive(
              version: '1.1.0',
              minDecaidVersion: '0.9.6',
              marker: 'replacement',
            ),
          ),
          throwsA(isA<PluginIncompatibleException>()),
        );
        final report = await withGitHub(
          () => service.checkForPluginUpdates(automatic: true),
          tag: 'v1.1.0',
          package: archive(
            version: '1.1.0',
            minDecaidVersion: '0.9.6',
            marker: 'replacement',
          ),
        );

        expect(report.results.single.status, RemoteUpdateStatus.incompatible);
        expect(installedCode(), code);
        expect(
          File('${tempDir.path}/plugins/$id/manifest.json').readAsStringSync(),
          manifest,
        );
        expect(loader.getPluginManifest(id)?.version, '1.0.0');
        expect(service.sourceFor(id)?.releaseTag, 'v1.0.0');
        expect(await tokenIsSet(), isTrue);
        expect(provenance['releaseTag'], 'v1.0.0');
      },
    );
  });
}
