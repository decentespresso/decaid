import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:reaprime/src/skin_feature/skin_view.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _FakeUrlLauncher extends Fake
    with MockPlatformInterfaceMixin
    implements UrlLauncherPlatform {
  _FakeUrlLauncher({this.supportsInApp = true, this.onLaunch});

  final bool supportsInApp;
  final Future<bool> Function()? onLaunch;
  final List<PreferredLaunchMode> launchedModes = [];

  @override
  Future<bool> supportsMode(PreferredLaunchMode mode) async =>
      mode != PreferredLaunchMode.inAppBrowserView || supportsInApp;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launchedModes.add(options.mode);
    return onLaunch?.call() ?? true;
  }
}

void main() {
  final uri = Uri.parse('https://decentespresso.com/dcamp');
  late UrlLauncherPlatform original;
  late List<Uri> fallbacks;

  setUp(() {
    original = UrlLauncherPlatform.instance;
    fallbacks = [];
  });

  tearDown(() => UrlLauncherPlatform.instance = original);

  Future<void> fallback(Uri uri) async => fallbacks.add(uri);

  test('opens the in-app browser without falling back', () async {
    final launcher = _FakeUrlLauncher();
    UrlLauncherPlatform.instance = launcher;

    await launchInAppBrowser(uri, fallback: fallback);

    expect(launcher.launchedModes, [PreferredLaunchMode.inAppBrowserView]);
    expect(fallbacks, isEmpty);
  });

  test('respects early dismissal without opening the system browser', () async {
    final launcher = _FakeUrlLauncher(onLaunch: () async => false);
    UrlLauncherPlatform.instance = launcher;

    await launchInAppBrowser(uri, fallback: fallback);

    expect(launcher.launchedModes, [PreferredLaunchMode.inAppBrowserView]);
    expect(fallbacks, isEmpty);
  });

  test('falls back when the in-app browser fails to launch', () async {
    UrlLauncherPlatform.instance = _FakeUrlLauncher(
      onLaunch: () => throw PlatformException(code: 'Error'),
    );

    await launchInAppBrowser(uri, fallback: fallback);

    expect(fallbacks, [uri]);
  });

  test('falls back when the platform has no in-app browser', () async {
    final launcher = _FakeUrlLauncher(supportsInApp: false);
    UrlLauncherPlatform.instance = launcher;

    await launchInAppBrowser(uri, fallback: fallback);

    expect(launcher.launchedModes, isEmpty);
    expect(fallbacks, [uri]);
  });
}
