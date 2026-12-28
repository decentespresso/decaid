import 'dart:convert';

import 'package:flutter/services.dart';

class TranslationEntry {
  const TranslationEntry({
    required this.keys,
    required this.english,
    required this.current,
  });

  final List<String> keys;
  final String english;
  final String current;
}

class TranslationCatalog {
  TranslationCatalog(Map<String, String> english, Map<String, String> localized)
    : _templates = [
        for (final MapEntry(:key, :value) in english.entries)
          for (final current in _pluralForms(localized[key] ?? value))
            _Template(key, _pluralForms(value).last, current),
      ];

  static Future<TranslationCatalog> load(
    AssetBundle bundle,
    String localeName,
  ) async => TranslationCatalog(
    await _read(bundle, 'en'),
    await _read(bundle, localeName),
  );

  static Future<Map<String, String>> _read(
    AssetBundle bundle,
    String localeName,
  ) async {
    final source = await bundle.loadString(
      'lib/src/localization/app_$localeName.arb',
    );
    return {
      for (final MapEntry(:key, :value)
          in (jsonDecode(source) as Map<String, dynamic>).entries)
        if (!key.startsWith('@')) key: value as String,
    };
  }

  final List<_Template> _templates;

  TranslationEntry? find(String shown) {
    final text = shown.trim();
    final matches = _templates
        .where((template) => template.pattern.hasMatch(text))
        .toList();
    if (matches.isEmpty) return null;
    matches.sort((a, b) => b.literalLength.compareTo(a.literalLength));
    final best = matches.first;
    final same = matches.where((match) => match.current == best.current);
    return TranslationEntry(
      keys: {for (final match in same) match.key}.toList(),
      english: {for (final match in same) match.english}.join(' / '),
      current: best.current,
    );
  }

  static List<String> placeholders(String template) =>
      {for (final match in _placeholder.allMatches(template)) match[0]!}
          .toList();
}

final _placeholder = RegExp(r'\{\w+\}');
final _pluralBranch = RegExp(r'(?:=\d+|\w+)\{((?:[^{}]|\{\w+\})*)\}');
final _letter = RegExp(r'\p{L}', unicode: true);

List<String> _pluralForms(String template) {
  if (!template.startsWith('{count, plural,')) return [template];
  return [for (final branch in _pluralBranch.allMatches(template)) branch[1]!];
}

class _Template {
  _Template(this.key, this.english, this.current)
    : literalLength = current.replaceAll(_placeholder, '').trim().length,
      pattern = _patternFor(current.trim());

  final String key;
  final String english;
  final String current;
  final int literalLength;
  final RegExp pattern;

  static RegExp _patternFor(String template) {
    final literals = template.split(_placeholder);
    if (!literals.any(_letter.hasMatch)) return RegExp(r'(?!)');
    return RegExp(
      '^${literals.map(RegExp.escape).join('.*')}\$',
      caseSensitive: false,
      dotAll: true,
    );
  }
}
