import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:reaprime/src/plugins/plugin_surface_marker.dart';
import 'package:reaprime/src/settings/plugin_surface_sheet.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _Launcher extends Fake
    with MockPlatformInterfaceMixin
    implements UrlLauncherPlatform {
  bool result = true;
  final launches = <({String url, LaunchOptions options})>[];

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launches.add((url: url, options: options));
    return result;
  }
}

void main() {
  final surface = Uri.parse(
    'http://localhost:8080/api/v1/plugins/p/setup?ui=1&surface=setup',
  );

  test('surface URLs carry embed, theme and lang', () {
    final themed = themedPluginSurfaceUri(
      surface,
      brightness: Brightness.dark,
      lang: 'de-DE',
    );
    expect(themed.path, surface.path);
    expect(themed.queryParameters, {
      'ui': '1',
      'surface': 'setup',
      'embed': '1',
      'theme': 'dark',
      'lang': 'de-DE',
    });
    expect(
      themedPluginSurfaceUri(
        surface,
        brightness: Brightness.light,
        embed: false,
      ).queryParameters,
      {'ui': '1', 'surface': 'setup', 'theme': 'light'},
    );
  });

  test('only a close message closes the sheet', () {
    expect(
      isPluginSurfaceCloseMessage([
        {'type': 'close'},
      ]),
      isTrue,
    );
    expect(isPluginSurfaceCloseMessage(const []), isFalse);
    expect(isPluginSurfaceCloseMessage(const ['close']), isFalse);
    expect(
      isPluginSurfaceCloseMessage([
        {'type': 'navigate'},
      ]),
      isFalse,
    );
  });

  test(
    'sheet user agent uses platform default plus marker cross-platform',
    () async {
      final resolved = await resolvePluginSurfaceUserAgent(
        readDefaultUserAgent: () async => 'Mozilla/5.0 PlatformDefault',
      );
      expect(
        resolved,
        'Mozilla/5.0 PlatformDefault $pluginSurfaceSheetUserAgentToken',
      );
      expect(isPluginSurfaceSheetRequest(resolved), isTrue);

      final fallback = await resolvePluginSurfaceUserAgent(
        readDefaultUserAgent: () async => throw UnsupportedError('no default'),
      );
      expect(
        fallback,
        '$pluginSurfaceFallbackUserAgent $pluginSurfaceSheetUserAgentToken',
      );
      expect(isPluginSurfaceSheetRequest(fallback), isTrue);

      expect(composePluginSurfaceUserAgent(resolved), resolved);
      expect(
        composePluginSurfaceUserAgent(''),
        '$pluginSurfaceFallbackUserAgent $pluginSurfaceSheetUserAgentToken',
      );
      expect(
        createPluginSurfaceWebViewSettings(userAgent: 'Custom/1').userAgent,
        'Custom/1 $pluginSurfaceSheetUserAgentToken',
      );
    },
  );

  test('navigation stays on the surface origin', () {
    expect(
      isSameSurfaceOrigin(surface, Uri.parse('http://localhost:8080/x')),
      isTrue,
    );
    expect(
      isSameSurfaceOrigin(surface, Uri.parse('http://localhost:8081/x')),
      isFalse,
    );
    expect(
      isSameSurfaceOrigin(surface, Uri.parse('https://example.com/')),
      isFalse,
    );
    expect(
      isSameSurfaceOrigin(
        surface,
        Uri.parse('http://user:secret@localhost:8080/x'),
      ),
      isFalse,
    );
  });

  test('webview settings disable file, content and subframe bridges', () {
    final settings = createPluginSurfaceWebViewSettings();

    expect(
      settings.userAgent,
      '$pluginSurfaceFallbackUserAgent $pluginSurfaceSheetUserAgentToken',
    );
    expect(settings.applicationNameForUserAgent, isEmpty);
    expect(settings.javaScriptEnabled, isTrue);
    expect(settings.javaScriptCanOpenWindowsAutomatically, isFalse);
    expect(settings.javaScriptBridgeForMainFrameOnly, isTrue);
    expect(settings.javaScriptHandlersForMainFrameOnly, isTrue);
    expect(
      settings.javaScriptBridgeOriginAllowList,
      pluginSurfaceOriginAllowList,
    );
    expect(
      settings.javaScriptHandlersOriginAllowList,
      pluginSurfaceHandlerOriginAllowList,
    );
    expect(settings.pluginScriptsOriginAllowList, pluginSurfaceOriginAllowList);
    expect(settings.pluginScriptsForMainFrameOnly, isTrue);
    expect(
      settings.regexToCancelSubFramesLoading,
      pluginSurfaceSubFrameCancelPattern,
    );
    expect(settings.allowFileAccess, isFalse);
    expect(settings.allowContentAccess, isFalse);
    expect(settings.allowFileAccessFromFileURLs, isFalse);
    expect(settings.allowUniversalAccessFromFileURLs, isFalse);
    expect(settings.useShouldOverrideUrlLoading, isTrue);
    expect(settings.useShouldInterceptRequest, isTrue);
    expect(settings.transparentBackground, isTrue);
    expect(settings.cacheEnabled, isFalse);
  });

  test('native subframe cancellation only permits the surface origin', () {
    final pattern = RegExp(pluginSurfaceSubFrameCancelPattern);
    for (final allowed in [
      'http://localhost:8080',
      'http://localhost:8080/',
      'http://localhost:8080/api/v1/plugins/p/setup',
      'http://localhost:8080?ui=1&surface=setup',
      'http://localhost:8080#section',
    ]) {
      expect(pattern.hasMatch(allowed), isFalse, reason: allowed);
    }
    for (final blocked in [
      'https://example.com/',
      'http://localhost:8081/other',
      'http://localhost:8080.evil.example/',
      'http://localhost:80800/',
      'http://localhost:8080@evil.example/',
      'http://user@localhost:8080/',
      'https://localhost:8080/x',
      'data:text/html,<iframe></iframe>',
      'file:///etc/passwd',
      'https://example.com/\nhttp://localhost:8080/',
    ]) {
      expect(pattern.hasMatch(blocked), isTrue, reason: blocked);
    }
  });

  test('handler origin allow list matches only the exact surface origin', () {
    final pattern = RegExp(pluginSurfaceHandlerOriginAllowList.single);
    expect(pattern.hasMatch('http://localhost:8080'), isTrue);
    expect(pattern.hasMatch('http://localhost:8080.evil.example'), isFalse);
    expect(pattern.hasMatch('http://user@localhost:8080'), isFalse);
    expect(pattern.hasMatch('https://localhost:8080'), isFalse);
  });

  test(
    'request interception blocks cross-origin resources and POST targets',
    () {
      expect(
        interceptPluginSurfaceRequest(
          surface,
          Uri.parse('http://localhost:8080/api/v1/plugins/p/submit'),
        ),
        isNull,
      );
      for (final target in [
        'https://example.com/form',
        'http://localhost:8081/submit',
        'http://user:secret@localhost:8080/submit',
        'file:///etc/passwd',
        'data:text/html,blocked',
      ]) {
        final response = interceptPluginSurfaceRequest(
          surface,
          Uri.parse(target),
        );
        expect(response, isNotNull, reason: target);
        expect(response!.statusCode, 403, reason: target);
        expect(response.reasonPhrase, 'Forbidden', reason: target);
        expect(response.data, isNotEmpty, reason: target);
      }
    },
  );

  group('classifyPluginSurfaceNavigation', () {
    test('allows same-origin main frames and subframes', () {
      for (final target in [
        'http://localhost:8080/api/v1/plugins/p/style.css',
        'http://localhost:8080/api/v1/plugins/p/setup?ui=1&surface=setup',
        'http://localhost:8080/api/v1/plugins/p/setup#section',
      ]) {
        for (final isForMainFrame in [true, false]) {
          expect(
            classifyPluginSurfaceNavigation(
              surface,
              Uri.parse(target),
              isForMainFrame: isForMainFrame,
            ),
            PluginSurfaceNavigation.allow,
            reason: '$target main=$isForMainFrame',
          );
        }
      }
    });

    test('opens only cross-origin main-frame http targets externally', () {
      for (final target in [
        'https://example.com/help',
        'http://example.com/help',
      ]) {
        expect(
          classifyPluginSurfaceNavigation(
            surface,
            Uri.parse(target),
            isForMainFrame: true,
          ),
          PluginSurfaceNavigation.openExternal,
          reason: target,
        );
      }
      for (final target in [
        'https://example.com/help',
        'http://localhost:8081/other',
      ]) {
        expect(
          classifyPluginSurfaceNavigation(
            surface,
            Uri.parse(target),
            isForMainFrame: false,
          ),
          PluginSurfaceNavigation.block,
          reason: target,
        );
      }
    });

    test('blocks unsupported schemes and missing targets', () {
      for (final target in [
        null,
        'file:///etc/passwd',
        'content://provider/file',
        'javascript:alert(1)',
        'data:text/html,<script>alert(1)</script>',
        'blob:http://localhost:8080/00000000-0000-0000-0000-000000000000',
        'myapp://open',
        'mailto:help@example.com',
        'https:///missing-host',
        'https://user:secret@example.invalid/',
      ]) {
        for (final isForMainFrame in [true, false]) {
          expect(
            classifyPluginSurfaceNavigation(
              surface,
              target == null ? null : Uri.parse(target),
              isForMainFrame: isForMainFrame,
            ),
            PluginSurfaceNavigation.block,
            reason: '$target main=$isForMainFrame',
          );
        }
      }
    });
  });

  testWidgets('opens a themed sheet with a title and a close button', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showPluginSurface(
                context,
                surface,
                title: 'E64 setup',
                useSheet: true,
                webView: const Text('page'),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final sheet = tester.widget<PluginSurfaceSheet>(
      find.byType(PluginSurfaceSheet),
    );
    expect(sheet.uri.queryParameters['embed'], '1');
    expect(sheet.uri.queryParameters['theme'], 'dark');
    expect(sheet.uri.queryParameters['lang'], 'en-US');
    expect(find.text('E64 setup'), findsOneWidget);
    expect(find.text('page'), findsOneWidget);
    expect(find.byTooltip('Open in Browser'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(PluginSurfaceSheet), findsNothing);
  });

  testWidgets(
    'repeated close button activations during dismissal keep the page beneath',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (pageContext) => Scaffold(
                      body: TextButton(
                        onPressed: () => showPluginSurface(
                          pageContext,
                          surface,
                          title: 'E64 setup',
                          useSheet: true,
                          webView: const Text('page'),
                        ),
                        child: const Text('open'),
                      ),
                    ),
                  ),
                ),
                child: const Text('base'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('base'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final closeButton = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.close),
      );
      closeButton.onPressed!();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(PluginSurfaceSheet), findsOneWidget);
      closeButton.onPressed!();
      await tester.pumpAndSettle();

      expect(find.byType(PluginSurfaceSheet), findsNothing);
      expect(find.text('open'), findsOneWidget);
      expect(find.text('base'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('retained close callback is inert after the sheet is disposed', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (pageContext) => Scaffold(
                    body: TextButton(
                      onPressed: () => showPluginSurface(
                        pageContext,
                        surface,
                        title: 'E64 setup',
                        useSheet: true,
                        webView: const Text('page'),
                      ),
                      child: const Text('open'),
                    ),
                  ),
                ),
              ),
              child: const Text('base'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('base'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final closeButton = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.close),
    );
    final retainedClose = closeButton.onPressed!;
    retainedClose();
    await tester.pumpAndSettle();
    expect(find.byType(PluginSurfaceSheet), findsNothing);
    expect(find.text('open'), findsOneWidget);

    expect(retainedClose, returnsNormally);
    await tester.pump();
    expect(find.text('open'), findsOneWidget);
    expect(find.text('base'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('close guard ignores repeated and delayed closes', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    BuildContext? sheetContext;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) {
                    sheetContext = context;
                    return const Scaffold(body: Text('sheet'));
                  },
                ),
              ),
              child: const Text('home'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();

    final guard = PluginSurfaceCloseGuard();
    expect(guard.take(sheetContext!), isTrue);
    navigatorKey.currentState!.pop();
    await tester.pump();
    expect(guard.take(sheetContext!), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);

    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
    final delayedContext = sheetContext!;
    final delayedGuard = PluginSurfaceCloseGuard();
    navigatorKey.currentState!.pop();
    await tester.pump();
    expect(delayedGuard.take(delayedContext), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    expect(delayedGuard.take(delayedContext), isFalse);
  });
  testWidgets('browser fallback distinguishes launch from native sheet', (
    tester,
  ) async {
    final original = UrlLauncherPlatform.instance;
    final launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    PluginSurfaceLaunchOutcome? outcome;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              outcome = await openPluginSurface(
                context,
                surface,
                title: 'E64 setup',
                useSheet: false,
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();

    expect(outcome, PluginSurfaceLaunchOutcome.externalBrowserOpened);
    final launched = Uri.parse(launcher.launches.single.url);
    expect(launched.queryParameters, {
      'ui': '1',
      'surface': 'setup',
      'theme': 'light',
      'lang': 'en-US',
    });
    expect(launched.queryParameters.containsKey('embed'), isFalse);

    outcome = null;
    launcher.result = false;
    await tester.tap(find.text('open'));
    await tester.pump();
    expect(outcome, PluginSurfaceLaunchOutcome.failed);
  });

  testWidgets(
    'rechecks validity after the user agent lookup before showing the sheet',
    (tester) async {
      final lookup = Completer<String>();
      var checks = 0;
      PluginSurfaceLaunchOutcome? outcome;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  outcome = await openPluginSurface(
                    context,
                    surface,
                    title: 'E64 setup',
                    useSheet: true,
                    webView: const Text('page'),
                    readDefaultUserAgent: () => lookup.future,
                    isStillValid: () {
                      checks++;
                      return false;
                    },
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      expect(checks, 0);
      expect(find.byType(PluginSurfaceSheet), findsNothing);

      lookup.complete('Mozilla/5.0 Test');
      await tester.pumpAndSettle();

      expect(checks, 1);
      expect(outcome, PluginSurfaceLaunchOutcome.failed);
      expect(find.byType(PluginSurfaceSheet), findsNothing);
    },
  );

  testWidgets('native sheet reports sheetClosed after dismissal', (
    tester,
  ) async {
    PluginSurfaceLaunchOutcome? outcome;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                outcome = await openPluginSurface(
                  context,
                  surface,
                  title: 'E64 setup',
                  useSheet: true,
                  webView: const Text('page'),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(outcome, isNull);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(outcome, PluginSurfaceLaunchOutcome.sheetClosed);
  });

  test('load state records only main-frame failures', () {
    final state = PluginSurfaceLoadState();
    state.recordError(
      WebResourceRequest(
        url: WebUri(surface.toString()),
        isForMainFrame: false,
      ),
    );
    expect(state.failed, isFalse);
    state.recordError(WebResourceRequest(url: WebUri(surface.toString())));
    expect(state.failed, isFalse);
    state.recordError(
      WebResourceRequest(url: WebUri(surface.toString()), isForMainFrame: true),
    );
    expect(state.failed, isTrue);
  });

  testWidgets('native sheet reports failed after a main-frame load failure', (
    tester,
  ) async {
    PluginSurfaceLaunchOutcome? outcome;
    final loadState = PluginSurfaceLoadState();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                outcome = await openPluginSurface(
                  context,
                  surface,
                  title: 'E64 setup',
                  useSheet: true,
                  webView: const Text('failed page'),
                  loadState: loadState,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(outcome, isNull);
    loadState.recordError(
      WebResourceRequest(url: WebUri(surface.toString()), isForMainFrame: true),
    );
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(outcome, PluginSurfaceLaunchOutcome.failed);
  });

  testWidgets('native sheet ignores subresource failures', (tester) async {
    PluginSurfaceLaunchOutcome? outcome;
    final loadState = PluginSurfaceLoadState();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                outcome = await openPluginSurface(
                  context,
                  surface,
                  title: 'E64 setup',
                  useSheet: true,
                  webView: const Text('page'),
                  loadState: loadState,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    loadState.recordError(
      WebResourceRequest(
        url: WebUri('http://localhost:8080/api/v1/plugins/p/asset.js'),
        isForMainFrame: false,
      ),
    );
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(outcome, PluginSurfaceLaunchOutcome.sheetClosed);
  });
}
