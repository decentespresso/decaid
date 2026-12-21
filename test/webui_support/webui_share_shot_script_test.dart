import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/skin_feature/skin_publication_bridge.dart'
    show skinPublicationBridgeObjectName, skinPublicationShareStateName;
import 'package:reaprime/src/webui_support/webui_service.dart';

void main() {
  final script = buildSkinApiJavaScript(port: 24801);

  test('exposes shareShot using the native bridge when present', () {
    expect(script, contains('window.decentApp.shareShot=function('));
    expect(
      script,
      contains('var bridge=window.$skinPublicationBridgeObjectName;'),
    );
    expect(script, contains('typeof bridge.postMessage==="function"'));
    expect(script, contains('bridge.postMessage(JSON.stringify('));
    expect(script, contains('{id:id,serial:serial,shotId:shotId}'));
    expect(script, contains('window.$skinPublicationShareStateName'));
  });

  test('never sends host authority from page JavaScript', () {
    expect(script, isNot(contains('X-Decent-Skin-Context')));
    expect(script, isNot(contains('x-decent-skin-context')));
  });

  test('falls back to the dedicated HTTP route only without a bridge', () {
    expect(script, contains(':8080/api/v1/account/shots/share'));
    expect(script, contains('"Authorization"]="Bearer "+'));
    final bridgeBranch = script.indexOf(
      'typeof bridge.postMessage==="function"',
    );
    final httpBranch = script.indexOf(':8080/api/v1/account/shots/share');
    expect(bridgeBranch, greaterThan(0));
    expect(httpBranch, greaterThan(bridgeBranch));
  });
}
