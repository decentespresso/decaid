import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';

void main() {
  final script = buildSkinApiJavaScript(port: 24801);

  test('exposes shareShot against the dedicated publication route', () {
    expect(script, contains('window.decentApp.shareShot=function('));
    expect(script, contains(':8080/api/v1/account/shots/share'));
    expect(script, contains('"Authorization"]="Bearer "+'));
  });

  test('sends the host context only from the embedded skin', () {
    expect(
      script,
      contains(
        'if(window.__DECENT_HOST__&&typeof nonce==="string"&&nonce.length>0)'
        'headers["X-Decent-Skin-Context"]=nonce;',
      ),
    );
  });
}
