# Native app localization

## Decisions

- The native app follows the device language and falls back to English.
- A picker in Settings overrides it, because shared tablets are often set to
  another language. Values: `system`, `en`, `de`, `zh-Hans`, `zh-Hant`.
- `zh` is Simplified. `zh_Hant` is Traditional. Devices that report `zh_TW`,
  `zh_HK` or `zh_MO` without a script resolve to Traditional.
- Flutter `gen-l10n` with ARB files in `lib/src/localization`; no new package.
- `GET` and `POST /api/v1/settings` carry `language`, so skins and plugin pages
  can match the app. No bundled skin reads it yet.
- Settings export and import omit `language`: it is a per-device choice.

## Translation sources

Human-verified words come from the shared Decaid translation sheet, which has
one row for every English text in `app_en.arb`. All other Chinese texts are AI
translations and are marked for review in the sheet. Traditional Chinese was
converted from Simplified and needs the closest review. German covers the
launcher, the top-level Settings page and verified single words; every other
German text falls back to English.

## Scope

All native pages, including onboarding and startup placeholders, use
`context.l10n`. Messages that also leave the app through the API, storage or
logs stay English at the source; `AppLocalizations.message` translates them only
when they are shown, and returns unknown text unchanged.

In English on purpose: import report files, logs, product, device and plugin
names, plugin permission codes, and option values users must type exactly. Skins
and plugin pages carry their own translations.
