import 'dart:ui';

import 'package:collection/collection.dart';

enum AppLanguage {
  system('system', null, null),
  english('en', Locale('en'), 'English'),
  german('de', Locale('de'), 'Deutsch'),
  simplifiedChinese('zh-Hans', Locale('zh'), '简体中文'),
  traditionalChinese(
    'zh-Hant',
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    '繁體中文',
  );

  const AppLanguage(this.tag, this.locale, this.nativeName);

  final String tag;
  final Locale? locale;
  final String? nativeName;

  static AppLanguage? fromTag(String tag) =>
      values.firstWhereOrNull((language) => language.tag == tag);
}
