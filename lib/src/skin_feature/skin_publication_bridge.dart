import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/skin_feature/skin_webview_settings.dart';

const skinPublicationBridgeObjectName = 'decentShotPublication';
const skinPublicationShareStateName = '__DECENT_SHARE_STATE__';

typedef SkinPublicationSessionSource = ShotPublicationHostSession? Function();
typedef SkinPublicationReply = void Function(String data);
typedef SkinPublicationHostCall = Future<ShotPublicationResult> Function(
  ShotPublicationHostSession session, {
  required String serial,
  required String shotId,
});

/// Native WebView message bridge for the embedded skin publication path.
///
/// Authority comes only from the native message callback's origin and
/// main-frame provenance plus the live host session. The page supplies only
/// the shot operation (serial and shot id).
class SkinPublicationBridge {
  SkinPublicationBridge({
    required this.port,
    required this.publish,
    required this.currentSession,
    this.platform,
    this.androidWebMessageListenerSupported =
        defaultAndroidWebMessageListenerSupported,
    Logger? log,
  }) : _log = log ?? Logger('SkinPublicationBridge');

  final int port;
  final SkinPublicationHostCall publish;
  final SkinPublicationSessionSource currentSession;
  final TargetPlatform? platform;
  final Future<bool> Function() androidWebMessageListenerSupported;
  final Logger _log;
  bool _available = false;

  bool get isAvailable => _available;

  Future<void> attach(InAppWebViewController controller) async {
    _available = false;
    try {
      final supported = await resolveSkinPublicationHostSupport(
        platform: platform ?? defaultTargetPlatform,
        androidWebMessageListenerSupported: androidWebMessageListenerSupported,
      );
      if (!supported) return;
      if (!InAppWebViewController.isMethodSupported(
        PlatformInAppWebViewControllerMethod.addWebMessageListener,
      )) {
        return;
      }
      await controller.addWebMessageListener(
        WebMessageListener(
          jsObjectName: skinPublicationBridgeObjectName,
          allowedOriginRules: {'http://localhost:$port'},
          onPostMessage: _onPostMessage,
        ),
      );
      _available = true;
    } catch (error, stackTrace) {
      _log.warning('Publication host bridge unavailable', error, stackTrace);
    }
  }

  void _onPostMessage(
    WebMessage? message,
    WebUri? sourceOrigin,
    bool isMainFrame,
    PlatformJavaScriptReplyProxy replyProxy,
  ) {
    final data = message?.data;
    unawaited(
      handleNativeMessage(
        data: data is String ? data : null,
        sourceOrigin: sourceOrigin,
        isMainFrame: isMainFrame,
        reply: (reply) =>
            unawaited(replyProxy.postMessage(WebMessage(data: reply))),
      ),
    );
  }

  @visibleForTesting
  Future<void> handleNativeMessage({
    required Object? data,
    required WebUri? sourceOrigin,
    required bool isMainFrame,
    required SkinPublicationReply reply,
  }) async {
    final envelope = _parseEnvelope(data);
    final id = envelope?.id;
    if (envelope == null) {
      reply(
        _encode(
          id,
          const ShotPublicationResult(400, {
            'error': 'Body must be {"serial": string, "shotId": string}',
            'code': 'invalid_request',
          }),
        ),
      );
      return;
    }
    if (!_isTrustedNativeFrame(
      sourceOrigin: sourceOrigin,
      isMainFrame: isMainFrame,
    )) {
      reply(
        _encode(
          id,
          const ShotPublicationResult(403, {
            'error': 'This caller cannot publish shots',
            'code': 'not_permitted',
          }),
        ),
      );
      return;
    }
    final session = currentSession();
    if (session == null || session.port != port || !session.isLive) {
      reply(
        _encode(
          id,
          const ShotPublicationResult(409, {
            'error': 'The account or skin session changed; request again',
            'code': 'authorization_changed',
          }),
        ),
      );
      return;
    }
    try {
      final result = await publish(
        session,
        serial: envelope.serial,
        shotId: envelope.shotId,
      );
      reply(_encode(id, result));
    } catch (error, stackTrace) {
      _log.warning('Publication host bridge failed', error, stackTrace);
      reply(
        _encode(
          id,
          const ShotPublicationResult(500, {
            'error': 'Shot publication failed',
            'code': 'error',
          }),
        ),
      );
    }
  }

  bool _isTrustedNativeFrame({
    required WebUri? sourceOrigin,
    required bool isMainFrame,
  }) {
    if (!isMainFrame || sourceOrigin == null) return false;
    final uri = Uri.tryParse(sourceOrigin.toString());
    if (uri == null) return false;
    return uri.scheme == 'http' &&
        uri.host == 'localhost' &&
        uri.port == port &&
        uri.userInfo.isEmpty &&
        uri.path.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment;
  }

  static ({int id, String serial, String shotId})? _parseEnvelope(
    Object? data,
  ) {
    if (data is! String || data.isEmpty || data.length > 1024) return null;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map || decoded.length != 3) return null;
      final id = decoded['id'];
      final serial = decoded['serial'];
      final shotId = decoded['shotId'];
      if (id is! int || id < 0) return null;
      if (serial is! String || shotId is! String) return null;
      return (id: id, serial: serial, shotId: shotId);
    } on FormatException {
      return null;
    }
  }

  static String _encode(int? id, ShotPublicationResult result) =>
      jsonEncode({'id': id, ...result.toBridgeReply()});
}
