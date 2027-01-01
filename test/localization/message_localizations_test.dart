import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_presentation.dart';
import 'package:reaprime/src/skin_feature/skin_exit_instructions.dart';
import 'package:reaprime/src/util/remote_error.dart';

void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));
  final en = lookupAppLocalizations(const Locale('en'));

  test('translates fixed, parameterized and composed messages', () {
    expect(zh.message('Bluetooth is turned off.'), '蓝牙已关闭。');
    expect(
      zh.message('Scale Lunar did not respond within 10s.'),
      '秤 Lunar 在 10 秒内未响应。',
    );
    expect(
      zh.message(
        remoteErrorMessage(
          const SocketException('offline'),
          action: 'install the skin',
        ),
      ),
      '无法安装皮肤。 请检查网络连接后重试。',
    );
  });

  test('leaves unknown messages and English unchanged', () {
    expect(zh.message('Plugin says hi'), 'Plugin says hi');
    const message = 'Scale Lunar did not respond within 10s.';
    expect(en.message(message), message);
  });

  test('Traditional Chinese setup and settings surface labels differ', () {
    final zhHant = lookupAppLocalizations(
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    );
    expect(zhHant.pluginSetUpSurface, isNot(zhHant.settings));
  });

  test('translates every setup step label and skin guide', () {
    for (final step in onboardingStepPresentations.values) {
      expect(zh.message(step.stepLabel), isNot(step.stepLabel));
    }
    for (final platform in TargetPlatform.values) {
      expect(
        skinExitInstructions(platform, localize: zh.message),
        isNot(contains('open it')),
      );
    }
  });
}
