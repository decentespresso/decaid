import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_actions.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useEmptyAssetBundle);

  group('PluginLoaderService source updates', () {
    late Directory tempDir;
    late PluginLoaderService service;

    Map<String, dynamic> manifestJson(String id, {String version = '1.0.0'}) =>
        {
          'id': id,
          'author': 'Test',
          'name': 'Test plugin',
          'description': 'Test plugin',
          'version': version,
          'apiVersion': 1,
          'permissions': <String>[],
          'settings': <String, dynamic>{},
          'api': <Object>[],
        };

    String pluginJs(String id) =>
        '''
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''';

    Future<void> install(String id, {String version = '1.0.0'}) async {
      final dir = Directory('${tempDir.path}/source_${id}_$version')
        ..createSync(recursive: true);
      File('${dir.path}/manifest.json')
          .writeAsStringSync(jsonEncode(manifestJson(id, version: version)));
      File('${dir.path}/plugin.js').writeAsStringSync(pluginJs(id));
      await service.addPlugin(dir.path);
    }

    Future<void> update(String id, String version) =>
        service.updatePluginSource(
          id,
          manifestJson: manifestJson(id, version: version),
          pluginJs: '// $version\n${pluginJs(id)}',
        );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('plugin_loader_update');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => tempDir.path,
          );
      service = PluginLoaderService(kvStore: FakeKeyValueStoreService());
      await service.initialize();
      expect(service.availablePlugins, isEmpty);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await service.dispose();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('addPlugin rejects an older version of an installed plugin', () async {
      const id = 'versioned.reaplugin';
      await install(id, version: '2.0.0');

      await expectLater(
        install(id, version: '1.0.0'),
        throwsA(isA<PluginDowngradeException>()),
      );
      expect(service.getPluginManifest(id)?.version, '2.0.0');
    });

    test('addPlugin accepts the same or a newer version', () async {
      const id = 'versioned.reaplugin';
      await install(id, version: '2.0.0');

      await install(id, version: '2.0.0');
      expect(service.getPluginManifest(id)?.version, '2.0.0');

      await install(id, version: '2.0.1');
      expect(service.getPluginManifest(id)?.version, '2.0.1');
    });

    test('prerelease versions rank below their release', () async {
      const id = 'prerelease.reaplugin';
      await install(id, version: '1.0.0-beta.2');

      await expectLater(
        update(id, '1.0.0-beta.1'),
        throwsA(isA<PluginDowngradeException>()),
      );

      await update(id, '1.0.0');
      expect(service.getPluginManifest(id)?.version, '1.0.0');

      await expectLater(
        update(id, '1.0.0-rc.1'),
        throwsA(isA<PluginDowngradeException>()),
      );
    });

    test('updatePluginSource rejects a manifest id mismatch', () async {
      const id = 'mismatch.reaplugin';
      await install(id);

      await expectLater(
        service.updatePluginSource(
          id,
          manifestJson: manifestJson('other.reaplugin'),
          pluginJs: pluginJs(id),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(service.getPluginManifest('other.reaplugin'), isNull);
    });

    test('concurrent updates apply one at a time', () async {
      const id = 'concurrent.reaplugin';
      await install(id);

      await Future.wait([update(id, '1.1.0'), update(id, '1.2.0')]);

      final onDisk = jsonDecode(
        File('${tempDir.path}/plugins/$id/manifest.json').readAsStringSync(),
      );
      expect(onDisk['version'], '1.2.0');
      expect(service.getPluginManifest(id)?.version, '1.2.0');
      expect(
        File('${tempDir.path}/plugins/$id/plugin.js').readAsStringSync(),
        startsWith('// 1.2.0'),
      );
    });

    test('an update does not interleave with a concurrent unload', () async {
      const id = 'lifecycle.reaplugin';
      await install(id);
      await service.loadPlugin(id);

      await Future.wait([update(id, '1.1.0'), service.unloadPlugin(id)]);

      expect(service.isPluginLoaded(id), isFalse);
      expect(service.getPluginManifest(id)?.version, '1.1.0');
    });

    test('an update does not interleave with a concurrent load', () async {
      const id = 'lifecycle2.reaplugin';
      await install(id);

      await Future.wait([update(id, '1.1.0'), service.loadPlugin(id)]);

      expect(service.isPluginLoaded(id), isTrue);
      expect(service.getPluginManifest(id)?.version, '1.1.0');
    });

    test(
      'a failed write leaves the previous version installed and running',
      () async {
        const id = 'writefail.reaplugin';
        await install(id);
        await service.loadPlugin(id);
        Directory('${tempDir.path}/plugins/$id/plugin.js.staged')
            .createSync(recursive: true);

        await expectLater(
          update(id, '2.0.0'),
          throwsA(isA<FileSystemException>()),
        );

        expect(service.isPluginLoaded(id), isTrue);
        expect(service.getPluginManifest(id)?.version, '1.0.0');
        final onDisk = jsonDecode(
          File('${tempDir.path}/plugins/$id/manifest.json').readAsStringSync(),
        );
        expect(onDisk['version'], '1.0.0');
        expect(
          File('${tempDir.path}/plugins/$id/plugin.js').readAsStringSync(),
          pluginJs(id),
        );
      },
    );

    test('enablePlugin sets auto-load and loads under one lock', () async {
      const id = 'enable.reaplugin';
      await install(id);

      await service.enablePlugin(id);

      expect(service.isPluginLoaded(id), isTrue);
      expect(await service.shouldAutoLoad(id), isTrue);
    });

    test('enablePlugin leaves auto-load off when the load fails', () async {
      const id = 'enablefail.reaplugin';
      await install(id);
      File('${tempDir.path}/plugins/$id/plugin.js').writeAsStringSync(
        'function createPlugin() { throw new Error("boom"); }',
      );

      await expectLater(service.enablePlugin(id), throwsA(anything));

      expect(service.isPluginLoaded(id), isFalse);
      expect(await service.shouldAutoLoad(id), isFalse);
    });

    test('disablePlugin unloads and clears auto-load under one lock', () async {
      const id = 'disable.reaplugin';
      await install(id);
      await service.enablePlugin(id);

      await service.disablePlugin(id);

      expect(service.isPluginLoaded(id), isFalse);
      expect(await service.shouldAutoLoad(id), isFalse);
    });

    test('concurrent enable/disable end in a consistent state', () async {
      const id = 'togglerace.reaplugin';
      await install(id);

      await Future.wait([
        service.enablePlugin(id),
        service.disablePlugin(id),
        service.enablePlugin(id),
      ]);

      expect(service.isPluginLoaded(id), await service.shouldAutoLoad(id));
    });

    test('enable/disable do not interleave with a concurrent update', () async {
      const id = 'toggleupdate.reaplugin';
      await install(id);

      await Future.wait([
        service.enablePlugin(id),
        update(id, '1.1.0'),
        service.disablePlugin(id),
      ]);

      expect(service.getPluginManifest(id)?.version, '1.1.0');
      expect(service.isPluginLoaded(id), await service.shouldAutoLoad(id));
    });

    group('machine control grant', () {
      const id = 'skale.reaplugin';

      Future<void> installCode(String version, String code) async {
        final dir = Directory('${tempDir.path}/code_${id}_$version')
          ..createSync(recursive: true);
        File('${dir.path}/manifest.json')
            .writeAsStringSync(jsonEncode(manifestJson(id, version: version)));
        File('${dir.path}/plugin.js').writeAsStringSync(code);
        await service.addPlugin(dir.path);
      }

      test('a grant persists and can be revoked', () async {
        await install(id);
        expect(service.machineControlGranted(id), isFalse);

        await service.setMachineControlGrant(id, true);
        expect(service.machineControlGranted(id), isTrue);
        expect(service.pluginManager.machineControlGranted(id), isTrue);

        await service.setMachineControlGrant(id, false);
        expect(service.machineControlGranted(id), isFalse);
      });

      test('a source write that changes the code clears the grant', () async {
        await install(id);
        await service.setMachineControlGrant(id, true);

        await service.updatePluginSource(
          id,
          manifestJson: manifestJson(id, version: '1.0.1'),
          pluginJs: pluginJs(id),
        );
        expect(service.machineControlGranted(id), isTrue);

        await update(id, '1.0.2');
        expect(service.machineControlGranted(id), isFalse);
      });

      test(
        'a package install keeps the grant only for unchanged code',
        () async {
          await install(id);
          await service.setMachineControlGrant(id, true);

          await install(id, version: '1.1.0');
          expect(service.getPluginManifest(id)?.version, '1.1.0');
          expect(service.machineControlGranted(id), isTrue);

          await installCode('1.2.0', '// new code\n${pluginJs(id)}');
          expect(service.getPluginManifest(id)?.version, '1.2.0');
          expect(service.machineControlGranted(id), isFalse);
        },
      );

      const failingJs = 'function createPlugin() { throw new Error("boom"); }';

      test(
        'a source write that fails and rolls back keeps the grant',
        () async {
          await install(id);
          await service.loadPlugin(id);
          await service.setMachineControlGrant(id, true);

          await expectLater(
            service.updatePluginSource(
              id,
              manifestJson: manifestJson(id, version: '1.1.0'),
              pluginJs: failingJs,
            ),
            throwsA(anything),
          );

          expect(service.getPluginManifest(id)?.version, '1.0.0');
          expect(service.isPluginLoaded(id), isTrue);
          expect(service.machineControlGranted(id), isTrue);
        },
      );

      test(
        'a package install that fails and rolls back keeps the grant',
        () async {
          await install(id);
          await service.loadPlugin(id);
          await service.setMachineControlGrant(id, true);

          await expectLater(installCode('1.1.0', failingJs), throwsA(anything));

          expect(service.getPluginManifest(id)?.version, '1.0.0');
          expect(service.isPluginLoaded(id), isTrue);
          expect(service.machineControlGranted(id), isTrue);
        },
      );

      test('removing the plugin clears the grant', () async {
        await install(id);
        await service.setMachineControlGrant(id, true);

        await service.removePlugin(id);
        await install(id);

        expect(service.machineControlGranted(id), isFalse);
      });

      test('an unknown plugin cannot be granted', () async {
        await expectLater(
          service.setMachineControlGrant('missing.reaplugin', true),
          throwsA(isA<Exception>()),
        );
      });

      test(
        'review consent is rejected if the plugin changes before granting',
        () async {
          await install(id);
          final reviewed = service.getPluginManifest(id);
          expect(reviewed, isNotNull);
          await update(id, '1.1.0');
          await expectLater(
            service.setMachineControlGrant(
              id,
              true,
              reviewedManifest: reviewed,
            ),
            throwsA(isA<StateError>()),
          );
          expect(service.machineControlGranted(id), isFalse);
        },
      );

      test(
        'Review Allow grants machine control and clears the notice',
        () async {
          final reviewId = 'review.reaplugin';
          final api = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => api.close(force: true));
          api.listen((request) async {
            await request.drain<void>();
            request.response.write('{}');
            await request.response.close();
          });
          final dir = Directory('${tempDir.path}/review_source')
            ..createSync(recursive: true);
          final manifest = manifestJson(reviewId)
            ..['permissions'] = ['api', 'emit'];
          File('${dir.path}/manifest.json')
              .writeAsStringSync(jsonEncode(manifest));
          File('${dir.path}/plugin.js').writeAsStringSync('''
function createPlugin(host) {
  return { id: "$reviewId", onLoad() {
    fetch("http://127.0.0.1:${api.port}/api/v1/machine/state/espresso", { method: "PUT" })
      .then((r) => host.emit("refused", r.status));
  }};
}
''');
          await service.addPlugin(dir.path);
          service.pluginManager.hostApiPort = () => api.port;
          await service.loadPlugin(reviewId);
          await waitForNotification(
            service.pluginManager.notifications,
            (notices) => notices.any((notice) => notice.sourceId == reviewId),
          );
          await service.pluginManager.notifications.settled;
          final notice = service.pluginManager.notifications.value.singleWhere(
            (notice) => notice.sourceId == reviewId,
          );
          expect(notice.id, machineControlNoticeId);
          expect(
            notice.actions.single.type,
            NotificationActionType.reviewMachineControl,
          );
          expect(
            service.pluginManager.notifications.isConfirmed(notice),
            isTrue,
          );

          final actions = NotificationActions(
            center: service.pluginManager.notifications,
            onOpenAccount: () {},
            onReviewMachineControl: (notice) async {
              await service.setMachineControlGrant(notice.sourceId, true);
            },
          );
          addTearDown(actions.dispose);
          await actions.activate(notice, notice.actions.single);
          await service.pluginManager.notifications.settled;

          expect(service.machineControlGranted(reviewId), isTrue);
          expect(service.pluginManager.machineControlGranted(reviewId), isTrue);
          expect(
            service.pluginManager.notifications.value.where(
              (notice) => notice.sourceId == reviewId,
            ),
            isEmpty,
          );
        },
      );

      test('reloads and updates rebind a retained Review notice without another refused request', () async {
        const reviewId = 'reviewrebind.reaplugin';
        final api = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => api.close(force: true));
        var refusals = 0;
        final refusalEvents = service.pluginManager.emitStream.listen((event) {
          if (event['pluginId'] == reviewId && event['event'] == 'refused') {
            refusals++;
          }
        });
        addTearDown(refusalEvents.cancel);
        api.listen((request) async {
          await request.drain<void>();
          request.response.write('{}');
          await request.response.close();
        });
        final dir = Directory('${tempDir.path}/review_rebind_source')
          ..createSync(recursive: true);
        final manifest = manifestJson(reviewId)
          ..['permissions'] = ['api', 'emit'];
        File('${dir.path}/manifest.json')
            .writeAsStringSync(jsonEncode(manifest));
        File('${dir.path}/plugin.js').writeAsStringSync('''
function createPlugin(host) {
  return { id: "$reviewId", onLoad() {
    fetch("http://127.0.0.1:${api.port}/api/v1/machine/state/espresso", { method: "PUT" })
      .then((r) => host.emit("refused", r.status));
  }};
}
''');
        await service.addPlugin(dir.path);
        service.pluginManager.hostApiPort = () => api.port;
        await service.loadPlugin(reviewId);
        await waitForNotification(
          service.pluginManager.notifications,
          (notices) => notices.any((notice) => notice.sourceId == reviewId),
        );
        await service.pluginManager.notifications.settled;
        await pumpEventQueue();
        expect(refusals, 1);
        final initial = service.pluginManager.notifications.value.singleWhere(
          (notice) => notice.sourceId == reviewId,
        );
        expect(
          service.pluginManager.notifications.isConfirmed(initial),
          isTrue,
        );

        final quietPlugin =
            '''
function createPlugin(host) {
  return { id: "$reviewId", onLoad() {} };
}
''';
        File('${service.getPluginDirectory(reviewId)}/plugin.js')
            .writeAsStringSync(quietPlugin);
        await service.reloadPlugin(reviewId);
        await service.pluginManager.notifications.settled;
        await pumpEventQueue();
        expect(refusals, 1);
        final reloaded = service.pluginManager.notifications.value.singleWhere(
          (notice) => notice.sourceId == reviewId,
        );
        expect(reloaded.id, machineControlNoticeId);
        expect(
          service.pluginManager.notifications.isConfirmed(reloaded),
          isTrue,
        );

        final updatedManifest = manifestJson(reviewId, version: '1.0.1')
          ..['permissions'] = ['api', 'emit'];
        await service.updatePluginSource(
          reviewId,
          manifestJson: updatedManifest,
          pluginJs: quietPlugin,
        );
        await service.pluginManager.notifications.settled;
        await pumpEventQueue();
        expect(refusals, 1);
        final updated = service.pluginManager.notifications.value.singleWhere(
          (notice) => notice.sourceId == reviewId,
        );
        expect(updated.id, machineControlNoticeId);
        expect(
          service.pluginManager.notifications.isConfirmed(updated),
          isTrue,
        );

        final actions = NotificationActions(
          center: service.pluginManager.notifications,
          onOpenAccount: () {},
          onReviewMachineControl: (notice) async {
            final reviewed = service.getPluginManifest(notice.sourceId);
            if (reviewed == null) return;
            await service.setMachineControlGrant(
              notice.sourceId,
              true,
              reviewedManifest: reviewed,
            );
          },
        );
        addTearDown(actions.dispose);
        await actions.activate(updated, updated.actions.single);
        await service.pluginManager.notifications.settled;
        expect(service.machineControlGranted(reviewId), isTrue);
        expect(
          service.pluginManager.notifications.value.where(
            (notice) => notice.sourceId == reviewId,
          ),
          isEmpty,
        );
      });

      test('retained machine-control Review is rebound and activatable after restart', () async {
        final reviewId = 'reviewrestart.reaplugin';
        final api = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => api.close(force: true));
        var refusals = 0;
        void trackRefusals(PluginLoaderService target) {
          final subscription = target.pluginManager.emitStream.listen((event) {
            if (event['pluginId'] == reviewId && event['event'] == 'refused') {
              refusals++;
            }
          });
          addTearDown(subscription.cancel);
        }

        api.listen((request) async {
          await request.drain<void>();
          request.response.write('{}');
          await request.response.close();
        });
        final prefs = await SharedPreferences.getInstance();
        await service.dispose();
        service = PluginLoaderService(
          kvStore: FakeKeyValueStoreService(),
          notifications: NotificationCenter(preferences: prefs),
        );
        trackRefusals(service);
        await service.initialize();
        final dir = Directory('${tempDir.path}/review_restart_source')
          ..createSync(recursive: true);
        final manifest = manifestJson(reviewId)
          ..['permissions'] = ['api', 'emit'];
        File('${dir.path}/manifest.json')
            .writeAsStringSync(jsonEncode(manifest));
        File('${dir.path}/plugin.js').writeAsStringSync('''
function createPlugin(host) {
  return { id: "$reviewId", onLoad() {
    fetch("http://127.0.0.1:${api.port}/api/v1/machine/state/espresso", { method: "PUT" })
      .then((r) => host.emit("refused", r.status));
  }};
}
''');
        await service.addPlugin(dir.path);
        await service.setPluginAutoLoad(reviewId, true);
        service.pluginManager.hostApiPort = () => api.port;
        await service.loadPlugin(reviewId);
        await waitForNotification(
          service.pluginManager.notifications,
          (notices) => notices.any((notice) => notice.sourceId == reviewId),
        );
        await service.pluginManager.notifications.settled;
        await pumpEventQueue();
        expect(refusals, 1);
        final firstNotice = service.pluginManager.notifications.value
            .singleWhere((notice) => notice.sourceId == reviewId);
        expect(firstNotice.id, machineControlNoticeId);
        expect(
          service.pluginManager.notifications.isConfirmed(firstNotice),
          isTrue,
        );

        final quietPlugin =
            '''
function createPlugin(host) {
  return { id: "$reviewId", onLoad() {} };
}
''';
        final updatedManifest = manifestJson(reviewId, version: '1.0.1')
          ..['permissions'] = ['api', 'emit'];
        await service.updatePluginSource(
          reviewId,
          manifestJson: updatedManifest,
          pluginJs: quietPlugin,
        );
        await pumpEventQueue();
        expect(refusals, 1);

        await service.dispose();
        final restoredCenter = NotificationCenter(preferences: prefs);
        addTearDown(() async {
          await service.dispose();
          restoredCenter.dispose();
        });
        service = PluginLoaderService(
          kvStore: FakeKeyValueStoreService(),
          notifications: restoredCenter,
        );
        trackRefusals(service);
        await service.initialize();
        await restoredCenter.settled;
        await pumpEventQueue();
        expect(refusals, 1, reason: 'restart must not require a new refusal');

        final restored = restoredCenter.value.singleWhere(
          (notice) =>
              notice.sourceId == reviewId &&
              notice.id == machineControlNoticeId,
        );
        expect(restoredCenter.isConfirmed(restored), isTrue);

        final actions = NotificationActions(
          center: restoredCenter,
          onOpenAccount: () {},
          onReviewMachineControl: (notice) async {
            final reviewed = service.getPluginManifest(notice.sourceId);
            if (reviewed == null) return;
            await service.setMachineControlGrant(
              notice.sourceId,
              true,
              reviewedManifest: reviewed,
            );
          },
        );
        addTearDown(actions.dispose);
        await actions.activate(restored, restored.actions.single);
        await restoredCenter.settled;

        expect(service.machineControlGranted(reviewId), isTrue);
        expect(
          restoredCenter.value.where((notice) => notice.sourceId == reviewId),
          isEmpty,
        );
      });
    });
  });
}
