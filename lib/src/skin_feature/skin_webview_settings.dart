import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// Platforms where the pinned WebView plugin verifies the publication message
/// listener's origin and main-frame provenance natively.
///
/// Android uses `androidx.webkit.WebViewCompat.WebMessageListener` (runtime
/// `WebViewFeature.WEB_MESSAGE_LISTENER` guard). iOS and macOS derive
/// `sourceOrigin` and `isMainFrame` from `WKScriptMessage.frameInfo`. The
/// plugin implements the listener in JavaScript on Windows and has no
/// implementation on the Linux stub, so those platforms cannot prove native
/// provenance and stay confirmation-only.
bool isSkinPublicationHostPlatform(TargetPlatform platform) =>
    platform == TargetPlatform.android ||
    platform == TargetPlatform.iOS ||
    platform == TargetPlatform.macOS;

Future<bool> resolveSkinPublicationHostSupport({
  required TargetPlatform platform,
  required Future<bool> Function() androidWebMessageListenerSupported,
}) async {
  if (!isSkinPublicationHostPlatform(platform)) return false;
  if (platform != TargetPlatform.android) return true;
  try {
    return await androidWebMessageListenerSupported();
  } catch (_) {
    return false;
  }
}

Future<bool> defaultAndroidWebMessageListenerSupported() async =>
    await PlatformWebViewFeature.static().isFeatureSupported(
      WebViewFeature.WEB_MESSAGE_LISTENER,
    );
