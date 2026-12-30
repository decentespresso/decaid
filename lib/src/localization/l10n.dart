import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:reaprime/src/localization/app_localizations.dart';

export 'package:reaprime/src/localization/message_localizations.dart';

extension LocalizedContext on BuildContext {
  AppLocalizations get l10n =>
      AppLocalizations.of(this) ??
      lookupAppLocalizations(
        resolveAppLocale(
          PlatformDispatcher.instance.locales,
          AppLocalizations.supportedLocales,
        ),
      );
}

const _traditionalChineseRegions = {'TW', 'HK', 'MO'};

Locale resolveAppLocale(List<Locale>? preferred, Iterable<Locale> supported) =>
    basicLocaleListResolution(
      preferred?.map(_withChineseScript).toList(),
      supported,
    );

Locale _withChineseScript(Locale locale) =>
    locale.languageCode == 'zh' &&
        locale.scriptCode == null &&
        _traditionalChineseRegions.contains(locale.countryCode)
    ? Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hant',
        countryCode: locale.countryCode,
      )
    : locale;
