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

## Reporting a wrong translation

The Language picker in Settings has a "Flag Wrong Translations" switch, off by
default and off again after a restart. It shows a draggable flag button. The user
taps it, taps the wrong text, and enters a better one.

`TranslationReportGuard` keeps the tool away from machine control, so the first
Stop or Cancel tap always reaches its button. The flag, picker and hint are
absent on the skin, realtime shot, realtime steam and machine debug pages, also
under a dialog there. They disappear, and an open or still loading report
closes, when a connected machine leaves idle, scheduled idle, sleeping or needs
water, or when its state is unknown. Without a connected machine they are
available. A new page that controls the machine must be added to the guard and
opened under its route name.

The tap is hit-tested against the rendered page, so it works on native
pages without tagging each `Text`. `TranslationCatalog` matches the text against
the bundled ARB files to find its key and English source. The report
carries the template with its placeholders, not the values filled in on screen.
Text without a match, such as an account email or a device name, cannot be
reported because the issue is public.

Reports reuse `FeedbackService`: a verified Decent account is required, one
public GitHub issue labelled `translation` is created per report, and no logs or
system information are attached. A maintainer applies accepted wording to the
sheet and the ARB files; reports never change the app directly.

Texts inside skins and plugin pages cannot be selected because they are web
content.
