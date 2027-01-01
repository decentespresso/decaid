import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_actions.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/settings/plugin_surface_sheet.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _Launcher extends Fake
    with MockPlatformInterfaceMixin
    implements UrlLauncherPlatform {
  final launches = <({String url, LaunchOptions options})>[];

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launches.add((url: url, options: options));
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late NotificationCenter center;
  late NotificationActions actions;
  late Completer<bool> launch;
  final phases = <String>[];
  final action = NotificationAction(
    id: 'support',
    label: 'Support',
    type: NotificationActionType.openExternalUrl,
    url: Uri.parse('https://example.com/'),
  );
  final notice = NativeNotification(
    namespace: NotificationNamespace.plugin,
    sourceId: 'plugin',
    sourceName: 'Plugin',
    id: 'pause',
    message: 'Paused',
    actions: [action],
  );

  setUp(() async {
    phases.clear();
    launch = Completer<bool>();
    center = NotificationCenter();
    actions = NotificationActions(
      center: center,
      onOpenAccount: () {},
      launch: (_) => launch.future,
    );
    await center.publish(
      notice,
      binding: NotificationBinding(onAction: (_, phase) => phases.add(phase)),
    );
  });
  tearDown(() {
    actions.dispose();
    center.dispose();
  });

  testWidgets('default link actions use the external browser on iOS', (
    tester,
  ) async {
    final original = UrlLauncherPlatform.instance;
    final launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    try {
      actions.dispose();
      actions = NotificationActions(center: center, onOpenAccount: () {});
      await actions.activate(center.value.single, action);
      expect(launcher.launches.single.url, action.url.toString());
      expect(
        launcher.launches.single.options.mode,
        PreferredLaunchMode.externalApplication,
      );
      expect(phases, ['activated']);
    } finally {
      UrlLauncherPlatform.instance = original;
    }
  }, variant: TargetPlatformVariant({TargetPlatform.iOS}));

  test(
    'account actions navigate without opening an external browser',
    () async {
      var accountOpens = 0;
      actions.dispose();
      actions = NotificationActions(
        center: center,
        onOpenAccount: () => accountOpens++,
        launch: (_) async =>
            throw StateError('Account actions stay in the app'),
      );
      const account = NotificationAction(
        id: 'account',
        label: 'Sign In',
        type: NotificationActionType.openDecentAccount,
      );
      await center.publish(
        NativeNotification(
          namespace: notice.namespace,
          sourceId: notice.sourceId,
          sourceName: notice.sourceName,
          id: notice.id,
          message: notice.message,
          actions: const [account],
        ),
        binding: NotificationBinding(onAction: (_, phase) => phases.add(phase)),
      );
      await actions.activate(center.value.single, account);
      expect(accountOpens, 1);
      expect(phases, ['activated']);
    },
  );

  test(
    'read and popup closure cannot cancel a successful browser return',
    () async {
      final opening = actions.activate(center.value.single, action);
      await center.markRead(center.value);
      actions.didChangeAppLifecycleState(AppLifecycleState.inactive);
      actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
      launch.complete(true);
      await opening;
      expect(phases, ['activated', 'returned']);
      actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(phases, ['activated', 'returned']);
    },
  );

  test('failed launch cannot report return and can be retried', () async {
    final opening = actions.activate(center.value.single, action);
    actions.didChangeAppLifecycleState(AppLifecycleState.inactive);
    actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
    launch.complete(false);
    await opening;
    expect(phases, ['activated', 'failed']);
    expect(actions.errorFor(center.value.single), isNotNull);
  });

  for (final retire in [false, true]) {
    test(
      'update View handoff prevents reentry and honors retirement=$retire',
      () async {
        const view = NotificationAction(
          id: 'view',
          label: 'View',
          type: NotificationActionType.viewUpdate,
        );
        var preparations = 0;
        var confirmations = 0;
        final closing = Completer<void>();
        await center.publish(
          NativeNotification(
            namespace: NotificationNamespace.host,
            sourceId: 'app-update',
            sourceName: 'Decaid',
            id: '99.0.0',
            message: 'Update available: 99.0.0',
            actions: const [view],
          ),
          binding: NotificationBinding(
            onActivate: (_) async => confirmations++,
          ),
        );
        final current = center.value.last;
        Future<void> prepare() {
          preparations++;
          return closing.future;
        }

        final opening = actions.activate(
          current,
          view,
          beforeOpenUpdate: prepare,
        );
        await actions.activate(current, view, beforeOpenUpdate: prepare);
        expect(preparations, 1);
        expect(confirmations, 0);
        expect(actions.busy, isTrue);
        if (retire) {
          center.retireSource(NotificationNamespace.host, 'app-update');
        }
        closing.complete();
        await opening;
        expect(confirmations, retire ? 0 : 1);
        expect(actions.busy, isFalse);
      },
    );
  }

  test('plugin snapshots cannot acquire host update navigation', () {
    final snapshot = notice.toJson();
    expect(
      () => NativeNotification.fromJson({
        ...snapshot,
        'actions': [
          const NotificationAction(
            id: 'view',
            label: 'View',
            type: NotificationActionType.viewUpdate,
          ).toJson(),
        ],
      }),
      throwsFormatException,
    );
  });

  for (final retirement in ['replacement', 'removal', 'reload']) {
    test('$retirement invalidates a pending launch and return', () async {
      final opening = actions.activate(center.value.single, action);
      if (retirement == 'replacement') {
        await center.publish(
          NativeNotification(
            namespace: notice.namespace,
            sourceId: notice.sourceId,
            sourceName: notice.sourceName,
            id: notice.id,
            message: 'Changed',
            actions: [action],
          ),
          binding: NotificationBinding(),
        );
      } else if (retirement == 'removal') {
        await center.removeSource(NotificationNamespace.plugin, 'plugin');
      } else {
        center.retireSource(NotificationNamespace.plugin, 'plugin');
        await center.publish(notice, binding: NotificationBinding());
      }
      launch.complete(true);
      await opening;
      actions.didChangeAppLifecycleState(AppLifecycleState.hidden);
      actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(phases, ['activated']);
    });
  }

  group('host-routed actions', () {
    const surfaceAction = NotificationAction(
      id: 'open',
      label: 'Set up',
      type: NotificationActionType.openPluginSurface,
      href: '/api/v1/plugins/plugin/setup?ui=1&surface=setup',
    );
    const reviewAction = NotificationAction(
      id: 'review',
      label: 'Review',
      type: NotificationActionType.reviewMachineControl,
    );

    Future<NativeNotification> publish(NotificationAction action) async {
      await center.publish(
        NativeNotification(
          namespace: NotificationNamespace.plugin,
          sourceId: 'plugin',
          sourceName: 'Plugin',
          id: action.id,
          message: 'Needs you',
          actions: [action],
        ),
        binding: NotificationBinding(onAction: (_, phase) => phases.add(phase)),
      );
      return center.value.singleWhere((notice) => notice.id == action.id);
    }

    test('openPluginSurface opens the resolved href in the app', () async {
      final opened = <String>[];
      actions.dispose();
      actions = NotificationActions(
        center: center,
        onOpenAccount: () {},
        launch: (_) => throw StateError('no external launch'),
        onOpenPluginSurface: (notice, href, {isStillValid}) async {
          opened.add('${notice.sourceId} $href');
          return PluginSurfaceLaunchOutcome.sheetClosed;
        },
      );
      final notice = await publish(surfaceAction);

      await actions.activate(notice, notice.actions.single);

      expect(opened, ['plugin ${surfaceAction.href}']);
      expect(phases, ['activated', 'returned']);
      expect(actions.errorFor(notice), isNull);
    });

    test(
      'openPluginSurface validity rechecks the captured binding after opening',
      () async {
        final gate = Completer<void>();
        bool Function()? capturedValidity;
        bool? validAfterRetirement;
        actions.dispose();
        actions = NotificationActions(
          center: center,
          onOpenAccount: () {},
          launch: (_) => throw StateError('no external launch'),
          onOpenPluginSurface: (notice, href, {isStillValid}) async {
            capturedValidity = isStillValid;
            await gate.future;
            validAfterRetirement = capturedValidity?.call();
            return validAfterRetirement == true
                ? PluginSurfaceLaunchOutcome.sheetClosed
                : PluginSurfaceLaunchOutcome.failed;
          },
        );
        final notice = await publish(surfaceAction);

        final opening = actions.activate(notice, notice.actions.single);
        expect(capturedValidity, isNotNull);
        expect(capturedValidity!(), isTrue);

        center.retireSource(NotificationNamespace.plugin, 'plugin');
        gate.complete();
        await opening;

        expect(validAfterRetirement, isFalse);
        expect(phases, ['activated']);
        expect(actions.errorFor(notice), isNull);
      },
    );

    test(
      'openPluginSurface reports returned once when the sheet closes',
      () async {
        final opened = <String>[];
        final closed = Completer<PluginSurfaceLaunchOutcome>();
        actions.dispose();
        actions = NotificationActions(
          center: center,
          onOpenAccount: () {},
          launch: (_) => throw StateError('no external launch'),
          onOpenPluginSurface: (notice, href, {isStillValid}) {
            opened.add('${notice.sourceId} $href');
            return closed.future;
          },
        );
        final notice = await publish(surfaceAction);

        final opening = actions.activate(notice, notice.actions.single);
        expect(opened, ['plugin ${surfaceAction.href}']);
        expect(phases, ['activated']);
        expect(actions.busy, isTrue);

        await actions.activate(notice, notice.actions.single);
        expect(opened, hasLength(1));

        actions.didChangeAppLifecycleState(AppLifecycleState.inactive);
        actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
        expect(phases, ['activated']);
        expect(actions.busy, isTrue);

        closed.complete(PluginSurfaceLaunchOutcome.sheetClosed);
        await opening;
        expect(phases, ['activated', 'returned']);
        expect(actions.busy, isFalse);
        expect(actions.errorFor(notice), isNull);
      },
    );

    test(
      'retiring a notice while its sheet is open suppresses returned',
      () async {
        final closed = Completer<PluginSurfaceLaunchOutcome>();
        actions.dispose();
        actions = NotificationActions(
          center: center,
          onOpenAccount: () {},
          launch: (_) => throw StateError('no external launch'),
          onOpenPluginSurface: (_, _, {isStillValid}) => closed.future,
        );
        final notice = await publish(surfaceAction);

        final opening = actions.activate(notice, notice.actions.single);
        expect(phases, ['activated']);
        expect(actions.busy, isTrue);
        await center.removeSource(NotificationNamespace.plugin, 'plugin');
        closed.complete(PluginSurfaceLaunchOutcome.sheetClosed);
        await opening;

        expect(phases, ['activated']);
        expect(actions.busy, isFalse);
      },
    );

    test('a surface that throws reports failure without returned', () async {
      actions.dispose();
      actions = NotificationActions(
        center: center,
        onOpenAccount: () {},
        launch: (_) => throw StateError('no external launch'),
        onOpenPluginSurface: (_, _, {isStillValid}) async =>
            throw StateError('no sheet'),
      );
      final notice = await publish(surfaceAction);

      await actions.activate(notice, notice.actions.single);

      expect(phases, ['activated', 'failed']);
      expect(actions.busy, isFalse);
      expect(actions.errorFor(notice), isNotNull);
    });

    test('a surface that cannot open reports failure', () async {
      actions.dispose();
      actions = NotificationActions(
        center: center,
        onOpenAccount: () {},
        onOpenPluginSurface: (_, _, {isStillValid}) async =>
            PluginSurfaceLaunchOutcome.failed,
      );
      final notice = await publish(surfaceAction);

      await actions.activate(notice, notice.actions.single);

      expect(phases, ['activated', 'failed']);
      expect(actions.errorFor(notice), isNotNull);
    });

    test(
      'browser fallback reports returned after leave and resume, not on launch',
      () async {
        actions.dispose();
        actions = NotificationActions(
          center: center,
          onOpenAccount: () {},
          launch: (_) => throw StateError('no external launch'),
          onOpenPluginSurface: (_, _, {isStillValid}) async =>
              PluginSurfaceLaunchOutcome.externalBrowserOpened,
        );
        final notice = await publish(surfaceAction);

        await actions.activate(notice, notice.actions.single);
        expect(phases, ['activated']);
        expect(actions.busy, isFalse);

        actions.didChangeAppLifecycleState(AppLifecycleState.inactive);
        expect(phases, ['activated']);
        actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
        expect(phases, ['activated', 'returned']);
        actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
        expect(phases, ['activated', 'returned']);
      },
    );

    test(
      'browser fallback returning during launch reports returned once',
      () async {
        final outcome = Completer<PluginSurfaceLaunchOutcome>();
        actions.dispose();
        actions = NotificationActions(
          center: center,
          onOpenAccount: () {},
          launch: (_) => throw StateError('no external launch'),
          onOpenPluginSurface: (_, _, {isStillValid}) => outcome.future,
        );
        final notice = await publish(surfaceAction);

        final opening = actions.activate(notice, notice.actions.single);
        expect(phases, ['activated']);
        actions.didChangeAppLifecycleState(AppLifecycleState.inactive);
        actions.didChangeAppLifecycleState(AppLifecycleState.resumed);
        expect(phases, ['activated']);
        outcome.complete(PluginSurfaceLaunchOutcome.externalBrowserOpened);
        await opening;
        expect(phases, ['activated', 'returned']);
        expect(actions.busy, isFalse);
        expect(actions.errorFor(notice), isNull);
      },
    );

    test('reviewMachineControl asks the host, not the plugin', () async {
      final reviewed = <String>[];
      actions.dispose();
      actions = NotificationActions(
        center: center,
        onOpenAccount: () {},
        onReviewMachineControl: (notice) async => reviewed.add(notice.sourceId),
      );
      final notice = await publish(reviewAction);

      await actions.activate(notice, notice.actions.single);

      expect(reviewed, ['plugin']);
      expect(phases, isEmpty);
    });
  });
}
