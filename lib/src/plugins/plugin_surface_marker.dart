/// User-Agent token appended to the explicit User-Agent of the native plugin
/// surface sheet WebView.
///
/// Every request made by the sheet, including navigations, iframes and
/// redirects, carries this token. The host uses it to enforce the surface CSP
/// on executable documents admitted into the sheet without applying that policy
/// to ordinary browser requests to plugins without surfaces.
const pluginSurfaceSheetUserAgentToken = 'DecaidPluginSurface/1';

/// Base User-Agent used only when the platform cannot report its own default.
const pluginSurfaceFallbackUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

bool isPluginSurfaceSheetRequest(String? userAgent) =>
    userAgent != null &&
    userAgent.toLowerCase().contains(
      pluginSurfaceSheetUserAgentToken.toLowerCase(),
    );

String composePluginSurfaceUserAgent(String? baseUserAgent) {
  final base = baseUserAgent?.trim() ?? '';
  final effective = base.isEmpty ? pluginSurfaceFallbackUserAgent : base;
  if (isPluginSurfaceSheetRequest(effective)) return effective;
  return '$effective $pluginSurfaceSheetUserAgentToken';
}
