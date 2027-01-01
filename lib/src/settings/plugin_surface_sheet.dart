import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/plugins/plugin_surface_marker.dart';
import 'package:url_launcher/url_launcher.dart';

const pluginSurfaceOrigin = 'http://localhost:8080';
const pluginSurfaceHandlerName = 'pluginSurface';

final String pluginSurfaceOriginPattern = _escapeRegex(pluginSurfaceOrigin);
final String pluginSurfaceSubFrameCancelPattern =
    '^(?!$pluginSurfaceOriginPattern(?:[/?#]|\$))[\\s\\S]*\$';
final Set<String> pluginSurfaceOriginAllowList = Set.unmodifiable({
  pluginSurfaceOrigin,
});
final Set<String> pluginSurfaceHandlerOriginAllowList = Set.unmodifiable({
  '^$pluginSurfaceOriginPattern\$',
});

String _escapeRegex(String value) => value.replaceAllMapped(
  RegExp(r'[\\.^$*+?()\[\]{}|]'),
  (match) => '\\${match[0]}',
);

typedef PluginSurfaceLauncher = Future<bool> Function(Uri uri);

Uri themedPluginSurfaceUri(
  Uri uri, {
  required Brightness brightness,
  String? lang,
  bool embed = true,
}) => uri.replace(
  queryParameters: {
    ...uri.queryParameters,
    if (embed) 'embed': '1',
    'theme': brightness == Brightness.dark ? 'dark' : 'light',
    'lang': ?lang,
  },
);

bool get pluginSurfaceSheetSupported => !Platform.isLinux;

enum PluginSurfaceLaunchOutcome { sheetClosed, externalBrowserOpened, failed }

class PluginSurfaceLoadState {
  bool _failed = false;

  bool get failed => _failed;

  void recordError(WebResourceRequest request) {
    if (request.isForMainFrame != true) return;
    _failed = true;
  }
}

Future<String> resolvePluginSurfaceUserAgent({
  Future<String> Function()? readDefaultUserAgent,
}) async {
  try {
    final base =
        await (readDefaultUserAgent ??
            InAppWebViewController.getDefaultUserAgent)();
    return composePluginSurfaceUserAgent(base);
  } catch (_) {
    return composePluginSurfaceUserAgent(pluginSurfaceFallbackUserAgent);
  }
}

Future<PluginSurfaceLaunchOutcome> openPluginSurface(
  BuildContext context,
  Uri uri, {
  String? title,
  bool? useSheet,
  Widget? webView,
  PluginSurfaceLoadState? loadState,
  Future<String> Function()? readDefaultUserAgent,
  bool Function()? isStillValid,
}) async {
  final brightness = Theme.of(context).brightness;
  final lang = Localizations.maybeLocaleOf(context)?.toLanguageTag();
  if (!(useSheet ?? pluginSurfaceSheetSupported)) {
    final opened = await launchUrl(
      themedPluginSurfaceUri(
        uri,
        brightness: brightness,
        lang: lang,
        embed: false,
      ),
      mode: LaunchMode.inAppBrowserView,
    );
    return opened
        ? PluginSurfaceLaunchOutcome.externalBrowserOpened
        : PluginSurfaceLaunchOutcome.failed;
  }
  final state = loadState ?? PluginSurfaceLoadState();
  final userAgent = (webView == null || readDefaultUserAgent != null)
      ? await resolvePluginSurfaceUserAgent(
          readDefaultUserAgent: readDefaultUserAgent,
        )
      : null;
  if (!context.mounted) return PluginSurfaceLaunchOutcome.failed;
  if (isStillValid?.call() == false) {
    return PluginSurfaceLaunchOutcome.failed;
  }
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: PluginSurfaceSheet(
        uri: themedPluginSurfaceUri(uri, brightness: brightness, lang: lang),
        title: title,
        webView: webView,
        loadState: state,
        userAgent: userAgent,
      ),
    ),
  );
  return state.failed
      ? PluginSurfaceLaunchOutcome.failed
      : PluginSurfaceLaunchOutcome.sheetClosed;
}

Future<bool> showPluginSurface(
  BuildContext context,
  Uri uri, {
  String? title,
  bool? useSheet,
  Widget? webView,
  Future<String> Function()? readDefaultUserAgent,
  bool Function()? isStillValid,
}) async =>
    await openPluginSurface(
      context,
      uri,
      title: title,
      useSheet: useSheet,
      webView: webView,
      readDefaultUserAgent: readDefaultUserAgent,
      isStillValid: isStillValid,
    ) !=
    PluginSurfaceLaunchOutcome.failed;

class PluginSurfaceSheet extends StatefulWidget {
  const PluginSurfaceSheet({
    super.key,
    required this.uri,
    this.title,
    this.webView,
    this.loadState,
    this.userAgent,
  });

  final Uri uri;
  final String? title;
  final Widget? webView;
  final PluginSurfaceLoadState? loadState;
  final String? userAgent;

  @override
  State<PluginSurfaceSheet> createState() => _PluginSurfaceSheetState();
}

class _PluginSurfaceSheetState extends State<PluginSurfaceSheet> {
  final PluginSurfaceCloseGuard _closeGuard = PluginSurfaceCloseGuard();
  late final PluginSurfaceLoadState _loadState =
      widget.loadState ?? PluginSurfaceLoadState();

  void _handleJavaScriptMessage(List<dynamic> arguments) {
    if (!isPluginSurfaceCloseMessage(arguments)) return;
    _close();
  }

  void _close() {
    if (!mounted) return;
    if (!_closeGuard.take(context)) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final uri = widget.uri;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.title ?? '',
                  style: Theme.of(context).textTheme.titleMedium,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: context.l10n.openInBrowser,
                icon: const Icon(Icons.open_in_browser),
                onPressed: () => launchUrl(
                  uri.replace(
                    queryParameters: {...uri.queryParameters}..remove('embed'),
                  ),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              IconButton(
                tooltip: context.l10n.close,
                icon: const Icon(Icons.close),
                onPressed: _close,
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: widget.webView ?? _buildWebView(context)),
      ],
    );
  }

  Widget _buildWebView(BuildContext context) {
    final uri = widget.uri;
    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(uri.toString())),
      initialSettings: createPluginSurfaceWebViewSettings(
        userAgent: widget.userAgent,
      ),
      shouldInterceptRequest: (controller, request) =>
          interceptPluginSurfaceRequest(uri, request.url),
      onReceivedError: (_, request, _) => _loadState.recordError(request),
      onReceivedHttpError: (_, request, _) => _loadState.recordError(request),
      onWebViewCreated: (controller) => controller.addJavaScriptHandler(
        handlerName: pluginSurfaceHandlerName,
        callback: (arguments) {
          _handleJavaScriptMessage(arguments);
          return null;
        },
      ),
      shouldOverrideUrlLoading: (controller, action) async {
        final target = action.request.url;
        switch (classifyPluginSurfaceNavigation(
          uri,
          target,
          isForMainFrame: action.isForMainFrame,
        )) {
          case PluginSurfaceNavigation.allow:
            return NavigationActionPolicy.ALLOW;
          case PluginSurfaceNavigation.openExternal:
            await launchUrl(target!, mode: LaunchMode.externalApplication);
            return NavigationActionPolicy.CANCEL;
          case PluginSurfaceNavigation.block:
            return NavigationActionPolicy.CANCEL;
        }
      },
    );
  }
}

class PluginSurfaceCloseGuard {
  bool _closed = false;

  bool take(BuildContext context) {
    if (_closed || !context.mounted) return false;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return false;
    _closed = true;
    return true;
  }
}

enum PluginSurfaceNavigation { allow, openExternal, block }

PluginSurfaceNavigation classifyPluginSurfaceNavigation(
  Uri surface,
  Uri? target, {
  required bool isForMainFrame,
}) {
  if (target == null) return PluginSurfaceNavigation.block;
  if (isSameSurfaceOrigin(surface, target)) {
    return PluginSurfaceNavigation.allow;
  }
  if (!isForMainFrame) return PluginSurfaceNavigation.block;
  if ((target.scheme == 'http' || target.scheme == 'https') &&
      target.hasAuthority &&
      target.host.isNotEmpty &&
      target.userInfo.isEmpty) {
    return PluginSurfaceNavigation.openExternal;
  }
  return PluginSurfaceNavigation.block;
}

InAppWebViewSettings createPluginSurfaceWebViewSettings({String? userAgent}) =>
    InAppWebViewSettings(
      userAgent: composePluginSurfaceUserAgent(
        userAgent ?? pluginSurfaceFallbackUserAgent,
      ),
      javaScriptEnabled: true,
      javaScriptCanOpenWindowsAutomatically: false,
      javaScriptBridgeForMainFrameOnly: true,
      javaScriptBridgeOriginAllowList: pluginSurfaceOriginAllowList,
      javaScriptHandlersForMainFrameOnly: true,
      javaScriptHandlersOriginAllowList: pluginSurfaceHandlerOriginAllowList,
      pluginScriptsForMainFrameOnly: true,
      pluginScriptsOriginAllowList: pluginSurfaceOriginAllowList,
      regexToCancelSubFramesLoading: pluginSurfaceSubFrameCancelPattern,
      allowFileAccess: false,
      allowContentAccess: false,
      allowFileAccessFromFileURLs: false,
      allowUniversalAccessFromFileURLs: false,
      useShouldOverrideUrlLoading: true,
      useShouldInterceptRequest: true,
      transparentBackground: true,
      cacheEnabled: false,
    );

WebResourceResponse? interceptPluginSurfaceRequest(Uri surface, Uri target) {
  if (isSameSurfaceOrigin(surface, target)) return null;
  return WebResourceResponse(
    contentType: 'text/plain',
    contentEncoding: 'utf-8',
    statusCode: 403,
    reasonPhrase: 'Forbidden',
    headers: const {'Cache-Control': 'no-store'},
    data: Uint8List.fromList(utf8.encode('Blocked by Decaid')),
  );
}

bool isPluginSurfaceCloseMessage(List<dynamic> arguments) =>
    arguments.isNotEmpty &&
    arguments.first is Map &&
    (arguments.first as Map)['type'] == 'close';

bool isSameSurfaceOrigin(Uri surface, Uri target) =>
    surface.userInfo.isEmpty &&
    target.userInfo.isEmpty &&
    target.scheme == surface.scheme &&
    target.host == surface.host &&
    target.port == surface.port;
