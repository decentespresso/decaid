import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';

import '../helpers/mock_settings_service.dart';
import '../services/account/decent_proxy_service_test.dart'
    show FakeCredentialStore;

class _NoRemoteBundledStorage extends WebUIStorage {
  _NoRemoteBundledStorage(super.settingsController, {super.webUIDir});

  @override
  Future<List<RemoteUpdateItemResult>> checkRemoteBundledSkins() async =>
      const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpRoot;
  late Directory webUIDir;
  late SettingsController settings;
  late _NoRemoteBundledStorage storage;

  setUp(() async {
    tmpRoot = Directory.systemTemp.createTempSync('shot_publication_install');
    webUIDir = Directory('${tmpRoot.path}/web-ui')..createSync(recursive: true);
    settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    storage = _NoRemoteBundledStorage(settings);
    storage.debugInitWithWebUIDir(webUIDir);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tmpRoot.path,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    settings.dispose();
    if (tmpRoot.existsSync()) tmpRoot.deleteSync(recursive: true);
  });

  List<int> archiveFor(
    String id,
    String version, {
    Map<String, String> extraFiles = const {},
  }) {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string(
          '$id/skin-manifest.json',
          jsonEncode({'id': id, 'name': id, 'version': version}),
        ),
      )
      ..addFile(ArchiveFile.string('$id/index.html', '<html>$version</html>'));
    for (final entry in extraFiles.entries) {
      archive.addFile(ArchiveFile.string(entry.key, entry.value));
    }
    return ZipEncoder().encode(archive);
  }

  MockClient githubClient({
    required Map<String, String> etags,
    required Map<String, List<int>> archives,
  }) => MockClient((request) async {
    final repo = RegExp(
      r'https://github\.com/([^/]+/[^/]+)/archive/refs/heads/',
    ).firstMatch(request.url.toString())?.group(1);
    if (repo == null) return http.Response('', 404);
    if (request.method == 'HEAD') {
      return http.Response('', 200, headers: {'etag': etags[repo] ?? 'v1'});
    }
    final archive = archives[repo];
    if (archive == null) return http.Response('', 404);
    return http.Response.bytes(
      archive,
      200,
      headers: {'etag': etags[repo] ?? 'v1'},
    );
  });

  ShotPublicationHostView? viewFor(String skinId) {
    final installationId = storage.publicationInstallationIdForPath(
      '${webUIDir.path}/$skinId',
    );
    return ShotPublicationHostView(
      skinKey: 'skin:$skinId',
      skinLabel: skinId,
      installationId: installationId,
      port: 3001,
      servingGeneration: 1,
    );
  }

  WebUISkin installedForManifest(String manifestId) => storage.installedSkins
      .singleWhere((skin) => skin.manifestId == manifestId);

  String installedIdFor(String manifestId) =>
      installedForManifest(manifestId).id;

  String keyFor(String manifestId) => 'skin:${installedIdFor(manifestId)}';

  test('a reinstall from another source prompts again instead of reusing the grant', () async {
    final grants = ShotPublicationGrantStore(
      credentialStore: FakeCredentialStore(),
    );
    Future<void>? pendingReconcile;
    storage.publicationInstallationsChanged = () {
      pendingReconcile = grants.reconcileInstallations(
        storage.publicationInstallations,
      );
    };
    var prompts = 0;
    final authorizer = ShotPublicationAuthorizer(
      grants: grants,
      prompt: (details) async {
        prompts++;
        return ShotPublicationChoice.alwaysAllow;
      },
      currentAccountId: () async => 'acct-1',
      accountGeneration: () => 1,
      resolveToken: (_) => null,
      activeHostView: () => viewFor(installedIdFor('streamline.js')),
    );
    final session = ShotPublicationHostSession(port: 3001, isLive: () => true);

    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => githubClient(
        etags: {'acme/streamline': 'a-v1'},
        archives: {'acme/streamline': archiveFor('streamline.js', '1.0.0')},
      ),
    );
    await pendingReconcile;
    final firstSkinId = installedIdFor('streamline.js');
    final firstKey = 'skin:$firstSkinId';
    final firstInstall = viewFor(firstSkinId)!.installationId;
    expect(firstInstall, isNotNull);
    await authorizer.authorizeFromHost(
      session: session,
      serial: 'DE1-123',
      shotId: '1700000000',
    );
    expect(prompts, 1);
    expect(await grants.has(firstKey, firstInstall!, 'acct-1'), isTrue);

    await storage.removeSkin(firstSkinId);
    await pendingReconcile;
    await http.runWithClient(
      () => storage.installFromGitHub(
        'tadelv/streamline_project',
        branch: 'dist',
      ),
      () => githubClient(
        etags: {'tadelv/streamline_project': 'b-v1'},
        archives: {
          'tadelv/streamline_project': archiveFor('streamline.js', '2.0.0'),
        },
      ),
    );
    await pendingReconcile;
    final secondSkinId = installedIdFor('streamline.js');
    expect(secondSkinId, isNot(firstSkinId));
    final secondInstall = viewFor(secondSkinId)!.installationId;
    expect(secondInstall, isNotNull);
    expect(secondInstall, isNot(firstInstall));

    await authorizer.authorizeFromHost(
      session: session,
      serial: 'DE1-123',
      shotId: '1700000001',
    );
    expect(prompts, 2);
  });

  test(
    'an existing managed installation gets a stable host identity on upgrade',
    () async {
      final skinDir = Directory('${webUIDir.path}/alpha')..createSync();
      File('${skinDir.path}/skin-manifest.json').writeAsStringSync(
        jsonEncode({'id': 'alpha', 'name': 'Alpha', 'version': '1.0.0'}),
      );
      File('${skinDir.path}/index.html')
          .writeAsStringSync('<html>alpha</html>');
      File('${webUIDir.path}/.rea_metadata.json').writeAsStringSync(
        jsonEncode({
          'alpha': {
            'skinId': 'alpha',
            'sourceUrl': 'github_branch:acme/alpha@main',
            'installedAt': '2026-01-01T00:00:00.000',
          },
        }),
      );

      final fresh = _NoRemoteBundledStorage(settings, webUIDir: webUIDir);
      await fresh.initialize(downloadRemote: false);
      expect(fresh.publicationInstallations['skin:alpha'], isNull);

      await fresh.ensurePublicationInstallationIdentities();
      final assigned = fresh.publicationInstallations['skin:alpha'];
      expect(assigned, isNotNull);

      final reloaded = _NoRemoteBundledStorage(settings, webUIDir: webUIDir);
      await reloaded.initialize(downloadRemote: false);
      expect(reloaded.publicationInstallations['skin:alpha'], assigned);
    },
  );

  test(
    'remove then reinstall the same id from another source needs a new grant',
    () async {
      final grants = ShotPublicationGrantStore(
        credentialStore: FakeCredentialStore(),
      );
      Future<void>? pendingReconcile;
      storage.publicationInstallationsChanged = () {
        pendingReconcile = grants.reconcileInstallations(
          storage.publicationInstallations,
        );
      };

      final upstreamA = archiveFor('streamline.js', '1.0.0');
      final upstreamB = archiveFor('streamline.js', '2.0.0');

      await http.runWithClient(
        () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
        () => githubClient(
          etags: {'acme/streamline': 'a-v1'},
          archives: {'acme/streamline': upstreamA},
        ),
      );
      final firstSkinId = installedIdFor('streamline.js');
      final firstKey = 'skin:$firstSkinId';
      final firstInstall = storage.publicationInstallations[firstKey];
      expect(firstInstall, isNotNull);
      await grants.grant(
        skinKey: firstKey,
        skinLabel: 'streamline.js',
        accountId: 'acct-1',
        installationId: firstInstall!,
      );
      expect(await grants.has(firstKey, firstInstall, 'acct-1'), isTrue);

      await storage.removeSkin(firstSkinId);
      await pendingReconcile;
      expect(storage.publicationInstallations.containsKey(firstKey), isFalse);
      expect(await grants.has(firstKey, firstInstall, 'acct-1'), isFalse);

      await http.runWithClient(
        () => storage.installFromGitHub(
          'tadelv/streamline_project',
          branch: 'dist',
        ),
        () => githubClient(
          etags: {'tadelv/streamline_project': 'b-v1'},
          archives: {'tadelv/streamline_project': upstreamB},
        ),
      );
      final secondSkinId = installedIdFor('streamline.js');
      expect(secondSkinId, isNot(firstSkinId));
      final secondKey = 'skin:$secondSkinId';
      final secondInstall = storage.publicationInstallations[secondKey];
      expect(secondInstall, isNotNull);
      expect(secondInstall, isNot(firstInstall));
      expect(await grants.has(secondKey, secondInstall!, 'acct-1'), isFalse);
      expect(
        storage.getSkin(secondSkinId)!.reaMetadata!.sourceUrl,
        'github_branch:tadelv/streamline_project@dist',
      );
    },
  );

  test('an in-place update rotates the installation identity', () async {
    final etags = {'acme/streamline': 'v1'};
    final archives = {'acme/streamline': archiveFor('streamline.js', '1.0.0')};
    final client = githubClient(etags: etags, archives: archives);

    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => client,
    );
    final firstInstall =
        storage.publicationInstallations[keyFor('streamline.js')];
    expect(firstInstall, isNotNull);

    etags['acme/streamline'] = 'v2';
    archives['acme/streamline'] = archiveFor('streamline.js', '1.1.0');
    await http.runWithClient(() => storage.updateAllSkins(), () => client);

    final updatedInstall =
        storage.publicationInstallations[keyFor('streamline.js')];
    expect(updatedInstall, isNotNull);
    expect(updatedInstall, isNot(firstInstall));
    expect(
      File(
        '${webUIDir.path}/${installedIdFor('streamline.js')}/skin-manifest.json',
      ).readAsStringSync(),
      contains('1.1.0'),
    );
  });

  test(
    'a persisted installation identity survives restart without reassignment',
    () async {
      await http.runWithClient(
        () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
        () => githubClient(
          etags: {'acme/streamline': 'a-v1'},
          archives: {'acme/streamline': archiveFor('streamline.js', '1.0.0')},
        ),
      );
      final assigned =
          storage.publicationInstallations[keyFor('streamline.js')];
      expect(assigned, isNotNull);

      final fresh = _NoRemoteBundledStorage(settings, webUIDir: webUIDir);
      await fresh.initialize(downloadRemote: false);

      expect(fresh.publicationInstallations[keyFor('streamline.js')], assigned);
    },
  );

  test('a failed identity persistence rolls back the replacement and keeps the '
      'previous identity and grant', () async {
    final grants = ShotPublicationGrantStore(
      credentialStore: FakeCredentialStore(),
    );
    final etags = {'acme/streamline': 'v1'};
    final archives = {'acme/streamline': archiveFor('streamline.js', '1.0.0')};
    final client = githubClient(etags: etags, archives: archives);

    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => client,
    );
    final firstInstall =
        storage.publicationInstallations[keyFor('streamline.js')];
    expect(firstInstall, isNotNull);
    await grants.grant(
      skinKey: keyFor('streamline.js'),
      skinLabel: 'streamline.js',
      accountId: 'acct-1',
      installationId: firstInstall!,
    );

    etags['acme/streamline'] = 'v2';
    archives['acme/streamline'] = archiveFor('streamline.js', '1.1.0');
    var attempts = 0;
    storage.debugInstallationIdWriter = (file, contents) async {
      attempts++;
      throw FileSystemException('disk full', file.path);
    };

    await expectLater(
      http.runWithClient(
        () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
        () => client,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(attempts, 1);
    expect(storage.isSkinInstalled(installedIdFor('streamline.js')), isTrue);
    expect(
      File(
        '${webUIDir.path}/${installedIdFor('streamline.js')}/skin-manifest.json',
      ).readAsStringSync(),
      contains('1.0.0'),
    );
    expect(
      storage.publicationInstallations[keyFor('streamline.js')],
      firstInstall,
    );
    expect(
      await grants.has(keyFor('streamline.js'), firstInstall, 'acct-1'),
      isTrue,
    );

    storage.debugInstallationIdWriter = null;
    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => client,
    );
    expect(
      File(
        '${webUIDir.path}/${installedIdFor('streamline.js')}/skin-manifest.json',
      ).readAsStringSync(),
      contains('1.1.0'),
    );
    final updated = storage.publicationInstallations[keyFor('streamline.js')];
    expect(updated, isNotNull);
    expect(updated, isNot(firstInstall));
  });

  test(
    'a local package cannot plant the host installation identity file',
    () async {
      final local = Directory('${tmpRoot.path}/planted-source')
        ..createSync(recursive: true);
      File('${local.path}/skin-manifest.json').writeAsStringSync(
        jsonEncode({'id': 'planted', 'name': 'Planted', 'version': '1.0.0'}),
      );
      File('${local.path}/index.html')
          .writeAsStringSync('<html>planted</html>');
      File('${local.path}/.rea_installation_id').writeAsStringSync('forged-id');
      final nested = Directory('${local.path}/assets')..createSync();
      File('${nested.path}/.rea_installation_id')
          .writeAsStringSync('forged-nested');

      final installedId = await storage.installFromPath(local.path);

      final installed = '${webUIDir.path}/$installedId';
      expect(storage.getSkin(installedId)!.manifestId, 'planted');
      expect(
        File('$installed/index.html').readAsStringSync(),
        '<html>planted</html>',
      );
      expect(File('$installed/.rea_installation_id').existsSync(), isFalse);
      expect(
        File('$installed/assets/.rea_installation_id').existsSync(),
        isFalse,
      );
      expect(
        FileSystemEntity.typeSync(
          '$installed/.rea_installation_id',
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
      );
      expect(storage.publicationInstallationIdForPath(installed), isNull);
    },
  );

  test('a local package cannot plant the identity through a symlink', () async {
    final outside = File('${tmpRoot.path}/outside-id.txt')
      ..writeAsStringSync('forged-link');
    final linked = Directory('${tmpRoot.path}/linked-source')
      ..createSync(recursive: true);
    File('${linked.path}/skin-manifest.json').writeAsStringSync(
      jsonEncode({'id': 'linked', 'name': 'Linked', 'version': '1.0.0'}),
    );
    File('${linked.path}/index.html').writeAsStringSync('<html>linked</html>');
    Link('${linked.path}/.rea_installation_id').createSync(outside.path);

    final installedId = await storage.installFromPath(linked.path);

    final installed = '${webUIDir.path}/$installedId';
    expect(storage.getSkin(installedId)!.manifestId, 'linked');
    expect(
      FileSystemEntity.typeSync(
        '$installed/.rea_installation_id',
        followLinks: false,
      ),
      FileSystemEntityType.notFound,
    );
    expect(storage.publicationInstallationIdForPath(installed), isNull);
  });

  test(
    'a managed install rejects a planted identity and still owns its own',
    () async {
      await http.runWithClient(
        () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
        () => githubClient(
          etags: {'acme/streamline': 'a-v1'},
          archives: {
            'acme/streamline': archiveFor(
              'streamline.js',
              '1.0.0',
              extraFiles: {
                'streamline.js/.rea_installation_id': 'attacker-chosen',
                'streamline.js/assets/.rea_installation_id': 'attacker-nested',
              },
            ),
          },
        ),
      );

      final installed = '${webUIDir.path}/${installedIdFor('streamline.js')}';
      final assigned = storage.publicationInstallationIdForPath(installed);
      expect(assigned, isNotNull);
      expect(assigned, isNot('attacker-chosen'));
      expect(
        File('$installed/.rea_installation_id').readAsStringSync().trim(),
        assigned,
      );
      expect(
        File('$installed/assets/.rea_installation_id').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'a local package without host metadata has no installation identity',
    () async {
      final local = Directory('${tmpRoot.path}/local-source')
        ..createSync(recursive: true);
      File('${local.path}/skin-manifest.json').writeAsStringSync(
        jsonEncode({'id': 'local-skin', 'name': 'Local', 'version': '1.0.0'}),
      );
      File('${local.path}/index.html').writeAsStringSync('<html>local</html>');

      final installedId = await storage.installFromPath(local.path);

      expect(storage.isSkinInstalled(installedId), isTrue);
      expect(storage.getSkin(installedId)!.manifestId, 'local-skin');
      expect(
        storage.publicationInstallations.containsKey('skin:$installedId'),
        isFalse,
      );
      expect(
        storage.publicationInstallationIdForPath(
          '${webUIDir.path}/$installedId',
        ),
        isNull,
      );
    },
  );

  test('revoking a publication installation identity only removes the exact '
      'granted marker', () async {
    await http.runWithClient(
      () async {
        await storage.installFromGitHub('acme/streamline', branch: 'dist');
        await storage.installFromGitHub('acme/beta', branch: 'dist');
      },
      () => githubClient(
        etags: {'acme/streamline': 'a-v1', 'acme/beta': 'b-v1'},
        archives: {
          'acme/streamline': archiveFor('streamline.js', '1.0.0'),
          'acme/beta': archiveFor('beta', '1.0.0'),
        },
      ),
    );
    final streamlineId =
        storage.publicationInstallations[keyFor('streamline.js')];
    final betaId = storage.publicationInstallations[keyFor('beta')];
    expect(streamlineId, isNotNull);
    expect(betaId, isNotNull);

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: streamlineId!,
      ),
      isTrue,
    );
    expect(
      storage.publicationInstallations.containsKey(keyFor('streamline.js')),
      isFalse,
    );
    expect(
      File(
        '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
      ).existsSync(),
      isFalse,
    );
    expect(storage.publicationInstallations[keyFor('beta')], betaId);
    expect(
      File('${webUIDir.path}/${installedIdFor('beta')}/.rea_installation_id')
          .existsSync(),
      isTrue,
    );

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('beta'),
        installationId: 'other-installation',
      ),
      isTrue,
    );
    expect(
      File('${webUIDir.path}/${installedIdFor('beta')}/.rea_installation_id')
          .readAsStringSync()
          .trim(),
      betaId,
    );
  });

  test('revocation leaves a newer already-replaced installation identity', () async {
    final etags = {'acme/streamline': 'v1'};
    final archives = {'acme/streamline': archiveFor('streamline.js', '1.0.0')};
    final client = githubClient(etags: etags, archives: archives);
    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => client,
    );
    final firstId = storage.publicationInstallations[keyFor('streamline.js')];
    expect(firstId, isNotNull);

    etags['acme/streamline'] = 'v2';
    archives['acme/streamline'] = archiveFor('streamline.js', '1.1.0');
    await http.runWithClient(() => storage.updateAllSkins(), () => client);
    final replacedId =
        storage.publicationInstallations[keyFor('streamline.js')];
    expect(replacedId, isNotNull);
    expect(replacedId, isNot(firstId));

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: firstId!,
      ),
      isTrue,
    );
    expect(
      File(
        '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
      ).readAsStringSync().trim(),
      replacedId,
    );
    expect(
      storage.publicationInstallations[keyFor('streamline.js')],
      replacedId,
    );

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: replacedId!,
      ),
      isTrue,
    );
    expect(
      File(
        '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
      ).existsSync(),
      isFalse,
    );
  });

  test('a failed marker revocation is not confirmed and a retry checks the '
      'raw on-disk marker', () async {
    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => githubClient(
        etags: {'acme/streamline': 'a-v1'},
        archives: {'acme/streamline': archiveFor('streamline.js', '1.0.0')},
      ),
    );
    final id = storage.publicationInstallations[keyFor('streamline.js')]!;
    final marker = File(
      '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
    );
    var attempts = 0;
    storage.debugInstallationIdRevoker = (file) async {
      attempts++;
      throw FileSystemException('locked', file.path);
    };

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: id,
      ),
      isFalse,
    );
    expect(attempts, 1);
    expect(marker.readAsStringSync().trim(), id);
    expect(
      storage.publicationInstallationIdForPath(
        '${webUIDir.path}/${installedIdFor('streamline.js')}',
      ),
      id,
    );

    storage.debugInstallationIdRevoker = null;
    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: id,
      ),
      isTrue,
    );
    expect(marker.existsSync(), isFalse);
  });

  test('an unreadable installation identity is neither removed nor confirmed '
      'revoked', () async {
    if (Platform.isWindows) {
      markTestSkipped('requires POSIX file permissions');
      return;
    }
    if (Process.runSync('/usr/bin/id', ['-u']).stdout.toString().trim() ==
        '0') {
      markTestSkipped('root can read a chmod 000 marker');
      return;
    }
    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => githubClient(
        etags: {'acme/streamline': 'a-v1'},
        archives: {'acme/streamline': archiveFor('streamline.js', '1.0.0')},
      ),
    );
    final id = storage.publicationInstallations[keyFor('streamline.js')]!;
    final marker = File(
      '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
    );
    final locked = Process.runSync('chmod', ['000', marker.path]);
    expect(locked.exitCode, 0);
    try {
      expect(
        await storage.revokePublicationInstallationIdentity(
          skinKey: keyFor('streamline.js'),
          installationId: id,
        ),
        isFalse,
      );
      expect(
        FileSystemEntity.typeSync(marker.path, followLinks: false),
        FileSystemEntityType.file,
      );
    } finally {
      if (marker.existsSync()) {
        Process.runSync('chmod', ['600', marker.path]);
      }
    }
    expect(marker.readAsStringSync().trim(), id);

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: id,
      ),
      isTrue,
    );
    expect(marker.existsSync(), isFalse);
  });

  test('a malformed installation identity is not removed or confirmed revoked', () async {
    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => githubClient(
        etags: {'acme/streamline': 'a-v1'},
        archives: {'acme/streamline': archiveFor('streamline.js', '1.0.0')},
      ),
    );
    final id = storage.publicationInstallations[keyFor('streamline.js')]!;
    final marker = File(
      '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
    );
    marker.writeAsStringSync('not an installation id');

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: id,
      ),
      isFalse,
    );
    expect(marker.readAsStringSync(), 'not an installation id');
  });

  test('an indeterminate marker after a revocation attempt is not confirmed '
      'revoked', () async {
    await http.runWithClient(
      () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
      () => githubClient(
        etags: {'acme/streamline': 'a-v1'},
        archives: {'acme/streamline': archiveFor('streamline.js', '1.0.0')},
      ),
    );
    final id = storage.publicationInstallations[keyFor('streamline.js')]!;
    final marker = File(
      '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
    );
    storage.debugInstallationIdRevoker = (file) async {
      await file.writeAsString('corrupt marker');
    };

    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: id,
      ),
      isFalse,
    );
    storage.debugInstallationIdRevoker = null;
    expect(marker.readAsStringSync(), 'corrupt marker');
  });

  test(
    'revocation and skin removal serialize on the same skin destination',
    () async {
      await http.runWithClient(
        () => storage.installFromGitHub('acme/streamline', branch: 'dist'),
        () => githubClient(
          etags: {'acme/streamline': 'a-v1'},
          archives: {'acme/streamline': archiveFor('streamline.js', '1.0.0')},
        ),
      );
      final id = storage.publicationInstallations[keyFor('streamline.js')]!;
      final started = Completer<void>();
      final release = Completer<void>();
      storage.debugInstallationIdRevoker = (file) async {
        started.complete();
        await release.future;
        await file.delete();
      };
      final queueEvents = <(String, bool)>[];
      storage.skinDestinationQueueObserver = (skinId, queued) =>
          queueEvents.add((skinId, queued));

      final installationId = installedIdFor('streamline.js');
      final revocation = storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: id,
      );
      await started.future;
      final removal = storage.removeSkin(installationId);
      await pumpEventQueue();
      expect(queueEvents, contains((installationId, true)));

      storage.debugInstallationIdRevoker = null;
      storage.skinDestinationQueueObserver = null;
      release.complete();
      expect(await revocation, isTrue);
      await removal;
      expect(storage.isSkinInstalled(installationId), isFalse);
    },
  );

  test('a revoked identity is lazily assigned only on the next publication '
      'preparation', () async {
    await http.runWithClient(
      () async {
        await storage.installFromGitHub('acme/streamline', branch: 'dist');
        await storage.installFromGitHub('acme/beta', branch: 'dist');
      },
      () => githubClient(
        etags: {'acme/streamline': 'a-v1', 'acme/beta': 'b-v1'},
        archives: {
          'acme/streamline': archiveFor('streamline.js', '1.0.0'),
          'acme/beta': archiveFor('beta', '1.0.0'),
        },
      ),
    );
    final firstId = storage.publicationInstallations[keyFor('streamline.js')]!;
    final betaId = storage.publicationInstallations[keyFor('beta')]!;
    expect(
      await storage.revokePublicationInstallationIdentity(
        skinKey: keyFor('streamline.js'),
        installationId: firstId,
      ),
      isTrue,
    );
    expect(
      storage.publicationInstallations.containsKey(keyFor('streamline.js')),
      isFalse,
    );
    expect(storage.publicationInstallations[keyFor('beta')], betaId);

    await storage.ensurePublicationInstallationIdentities();

    final secondId = storage.publicationInstallations[keyFor('streamline.js')];
    expect(secondId, isNotNull);
    expect(secondId, isNot(firstId));
    expect(storage.publicationInstallations[keyFor('beta')], betaId);
    expect(
      File(
        '${webUIDir.path}/${installedIdFor('streamline.js')}/.rea_installation_id',
      ).readAsStringSync().trim(),
      secondId,
    );
  });
}
