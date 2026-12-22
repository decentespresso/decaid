import 'package:flutter/widgets.dart';

enum DialFinish {
  current('current', 'Current'),
  whiteGlass('white_glass', 'White glass'),
  darkGlass('dark_glass', 'Dark glass'),
  frosted('frosted', 'Frosted');

  final String wireName;
  final String label;
  const DialFinish(this.wireName, this.label);

  static DialFinish fromWire(String? value) => values.firstWhere(
    (finish) => finish.wireName == value,
    orElse: () => DialFinish.darkGlass,
  );
}

const String dialFontFamily = 'Lato';

const int dialDayStartHour = 7;
const int dialNightStartHour = 19;

bool isDialDaytime(DateTime now) =>
    now.hour >= dialDayStartHour && now.hour < dialNightStartHour;

DialFinish resolveDialFinish({
  required String storedFinish,
  required bool autoDayNight,
  required DateTime now,
}) {
  if (!autoDayNight) return DialFinish.fromWire(storedFinish);
  return isDialDaytime(now) ? DialFinish.whiteGlass : DialFinish.darkGlass;
}

@immutable
class DialTheme {
  final DialFinish finish;
  final Brightness brightness;
  final List<Color> backdrop;
  final Color backdropGlow;
  final Color backdropAccentGlow;
  final Color foreground;
  final Color muted;
  final Color mark;
  final Color number;
  final Color tick;
  final Color minorTick;
  final Color track;
  final Color active;
  final List<Color> arc;
  final Color touch;
  final Color knob;
  final Color core;
  final List<Color> brewGradient;
  final Color brewInk;
  final List<Color> stopGradient;
  final List<Color> pane;
  final List<Color> specular;
  final List<double> specularStops;
  final Color edge;
  final Color glint;
  final Color faint;
  final Color darkEdge;
  final Color buttonFill;
  final Color buttonLine;
  final Color border;
  final Color soft;
  final List<Color> discOuter;
  final List<Color> discInner;
  final Color discRim;
  final Color accent;
  final Color accentInk;
  final Color danger;
  final Color seriesPressure;
  final Color seriesFlow;
  final Color seriesTemperature;
  final Color seriesWeight;

  const DialTheme({
    required this.finish,
    required this.brightness,
    required this.backdrop,
    required this.backdropGlow,
    required this.backdropAccentGlow,
    required this.foreground,
    required this.muted,
    required this.mark,
    required this.number,
    required this.tick,
    required this.minorTick,
    required this.track,
    required this.active,
    required this.arc,
    required this.touch,
    required this.knob,
    required this.core,
    required this.brewGradient,
    required this.brewInk,
    required this.stopGradient,
    required this.pane,
    required this.specular,
    required this.specularStops,
    required this.edge,
    required this.glint,
    required this.faint,
    required this.darkEdge,
    required this.buttonFill,
    required this.buttonLine,
    required this.border,
    required this.soft,
    required this.discOuter,
    required this.discInner,
    required this.discRim,
    required this.accent,
    required this.accentInk,
    required this.danger,
    required this.seriesPressure,
    required this.seriesFlow,
    required this.seriesTemperature,
    required this.seriesWeight,
  });

  bool get isDark => brightness == Brightness.dark;

  static DialTheme of(DialFinish finish) => switch (finish) {
    DialFinish.current => current,
    DialFinish.whiteGlass => whiteGlass,
    DialFinish.darkGlass => darkGlass,
    DialFinish.frosted => frosted,
  };

  static const List<Color> _stopRed = [Color(0xFFFB6549), Color(0xFFC42D1F)];

  static const current = DialTheme(
    finish: DialFinish.current,
    brightness: Brightness.dark,
    backdrop: [Color(0xFF171514), Color(0xFF0F0F10), Color(0xFF090A0B)],
    backdropGlow: Color(0xFF34231A),
    backdropAccentGlow: Color(0x001F1915),
    foreground: Color(0xFFFFF8ED),
    muted: Color(0xFFB5B1AF),
    mark: Color(0xFFF7B76C),
    number: Color(0xFFE8C99F),
    tick: Color(0xFF635B51),
    minorTick: Color(0xFF998D7F),
    track: Color(0xFF3A3837),
    active: Color(0xFF90DFAE),
    arc: [Color(0xFFD87720), Color(0xFFFFB34D), Color(0xFFFFDDA0)],
    touch: Color(0xFFFFBC63),
    knob: Color(0xFF2C1B0E),
    core: Color(0xFFFFF0C5),
    brewGradient: [Color(0xFFFFD58F), Color(0xFFFFB45A), Color(0xFFF0932F)],
    brewInk: Color(0xFF2B1704),
    stopGradient: [Color(0xFFFF7757), Color(0xFFE33427)],
    pane: [Color(0x0AFFFFFF), Color(0x05FFFFFF)],
    specular: [Color(0x00FFFFFF), Color(0x00FFFFFF)],
    specularStops: [0, 1],
    edge: Color(0x12FFFFFF),
    glint: Color(0x22FFFFFF),
    faint: Color(0x10FFFFFF),
    darkEdge: Color(0x66000000),
    buttonFill: Color(0x0EFFFFFF),
    buttonLine: Color(0x14FFFFFF),
    border: Color(0x20FFFFFF),
    soft: Color(0xFF212226),
    discOuter: [Color(0xFF1F1E1D), Color(0xFF151516), Color(0xFF0C0D0E)],
    discInner: [Color(0xFF2A2827), Color(0xFF111113)],
    discRim: Color(0xFF2A2929),
    accent: Color(0xFFFFC371),
    accentInk: Color(0xFF271900),
    danger: Color(0xFFFF7757),
    seriesPressure: Color(0xFF2FA866),
    seriesFlow: Color(0xFF4A90E2),
    seriesTemperature: Color(0xFFE0605A),
    seriesWeight: Color(0xFFB98A2E),
  );

  static const whiteGlass = DialTheme(
    finish: DialFinish.whiteGlass,
    brightness: Brightness.light,
    backdrop: [Color(0xFFF8FBFF), Color(0xFFE7EEF7), Color(0xFFD6E1EE)],
    backdropGlow: Color(0xFFFFE2BD),
    backdropAccentGlow: Color(0xFFCADDF6),
    foreground: Color(0xFF182234),
    muted: Color(0xFF43546B),
    mark: Color(0xFF984109),
    number: Color(0xFF394962),
    tick: Color(0xFF768299),
    minorTick: Color(0xFF526180),
    track: Color(0x3840536E),
    active: Color(0xFF128654),
    arc: [Color(0xFFE84E07), Color(0xFFFF9225), Color(0xFFFFB44C)],
    touch: Color(0xFFFF8B25),
    knob: Color(0xFFFFFFFF),
    core: Color(0xFFFB8113),
    brewGradient: [Color(0xFFFFAF48), Color(0xFFFF791E), Color(0xFFF16312)],
    brewInk: Color(0xFF381B07),
    stopGradient: _stopRed,
    pane: [Color(0xBFFFFFFF), Color(0x78FFFFFF), Color(0xBEFBFDFF)],
    specular: [
      Color(0x9EFFFFFF),
      Color(0x0AFFFFFF),
      Color(0x00FFFFFF),
      Color(0x4FFFFFFF),
      Color(0x18FFFFFF),
    ],
    specularStops: [0, 0.35, 0.55, 0.89, 1],
    edge: Color(0xEBFFFFFF),
    glint: Color(0xEEFFFFFF),
    faint: Color(0x52FFFFFF),
    darkEdge: Color(0x3044587C),
    buttonFill: Color(0x99FFFFFF),
    buttonLine: Color(0xB8FFFFFF),
    border: Color(0x36415877),
    soft: Color(0xA6FFFFFF),
    discOuter: [Color(0xACFFFFFF), Color(0x47FFFFFF), Color(0x67FFFFFF)],
    discInner: [Color(0xA6FFFFFF), Color(0x70FFFFFF), Color(0x96FFFFFF)],
    discRim: Color(0xEBFFFFFF),
    accent: Color(0xFFA2490C),
    accentInk: Color(0xFFFFFFFF),
    danger: Color(0xFFC42D1F),
    seriesPressure: Color(0xFF128654),
    seriesFlow: Color(0xFF2A6FD6),
    seriesTemperature: Color(0xFFC8372D),
    seriesWeight: Color(0xFF9A6A00),
  );

  static const darkGlass = DialTheme(
    finish: DialFinish.darkGlass,
    brightness: Brightness.dark,
    backdrop: [Color(0xFF222B3A), Color(0xFF151B26), Color(0xFF0B0F16)],
    backdropGlow: Color(0xFF3A2A1F),
    backdropAccentGlow: Color(0xFF233552),
    foreground: Color(0xFFFFFAF3),
    muted: Color(0xFFD2D8DF),
    mark: Color(0xFFFFCB8C),
    number: Color(0xFFF3EDE6),
    tick: Color(0xFFA9B4C7),
    minorTick: Color(0xFFC7CEDB),
    track: Color(0x32E3E9F3),
    active: Color(0xFF81F8C1),
    arc: [Color(0xFFEA812D), Color(0xFFFFBD60), Color(0xFFFFDFAD)],
    touch: Color(0xFFFFC272),
    knob: Color(0xFF3B2715),
    core: Color(0xFFFFE8BF),
    brewGradient: [Color(0xFFFFE0AE), Color(0xFFFFBA66), Color(0xFFFFA348)],
    brewInk: Color(0xFF392009),
    stopGradient: _stopRed,
    pane: [Color(0x850B121D), Color(0xB5111722), Color(0x80141822)],
    specular: [
      Color(0x24FFFFFF),
      Color(0x00FFFFFF),
      Color(0x00FFFFFF),
      Color(0x19FFD0A6),
    ],
    specularStops: [0, 0.32, 0.74, 1],
    edge: Color(0x40FFFFFF),
    glint: Color(0x52FFFFFF),
    faint: Color(0x21FFFFFF),
    darkEdge: Color(0x66000000),
    buttonFill: Color(0x12FFFFFF),
    buttonLine: Color(0x24FFFFFF),
    border: Color(0x39ECF2FF),
    soft: Color(0x17F1F5FF),
    discOuter: [Color(0x4D0D131C), Color(0x670E1220), Color(0x6B0A1019)],
    discInner: [Color(0x70101723), Color(0xA8070D17), Color(0xA6171F2A)],
    discRim: Color(0x40FFFFFF),
    accent: Color(0xFFFFBF77),
    accentInk: Color(0xFF301905),
    danger: Color(0xFFFB6549),
    seriesPressure: Color(0xFF2FA866),
    seriesFlow: Color(0xFF4A90E2),
    seriesTemperature: Color(0xFFE0605A),
    seriesWeight: Color(0xFFB98A2E),
  );

  static const frosted = DialTheme(
    finish: DialFinish.frosted,
    brightness: Brightness.light,
    backdrop: [Color(0xFFCDEFF1), Color(0xFFDCD9F1), Color(0xFFFFDCCD)],
    backdropGlow: Color(0xFFF4F1FF),
    backdropAccentGlow: Color(0xFFB9E9E4),
    foreground: Color(0xFF162239),
    muted: Color(0xFF384864),
    mark: Color(0xFF283E66),
    number: Color(0xFF23385D),
    tick: Color(0xFF6C7897),
    minorTick: Color(0xFF4A5776),
    track: Color(0x30374E78),
    active: Color(0xFF107961),
    arc: [Color(0xFF2D416E), Color(0xFF4364A0), Color(0xFF7676BC)],
    touch: Color(0xFF455E99),
    knob: Color(0xFFFAFAFF),
    core: Color(0xFF3D5686),
    brewGradient: [Color(0xFF385582), Color(0xFF2F4874), Color(0xFF263D67)],
    brewInk: Color(0xFFFFFFFF),
    stopGradient: _stopRed,
    pane: [Color(0x92FFFFFF), Color(0x80FCF9FF)],
    specular: [Color(0x12FFFFFF), Color(0x05FFFFFF)],
    specularStops: [0, 1],
    edge: Color(0x8CFFFFFF),
    glint: Color(0x55FFFFFF),
    faint: Color(0x40FFFFFF),
    darkEdge: Color(0x00000000),
    buttonFill: Color(0x6EFFFFFF),
    buttonLine: Color(0x7AFFFFFF),
    border: Color(0x33485078),
    soft: Color(0x69FFFFFF),
    discOuter: [Color(0x9CFFFFFF), Color(0x6EF7F9FF)],
    discInner: [Color(0x61F8FCFF), Color(0x42FCF9FF)],
    discRim: Color(0x8CFFFFFF),
    accent: Color(0xFF2B466E),
    accentInk: Color(0xFFFFFFFF),
    danger: Color(0xFFC42D1F),
    seriesPressure: Color(0xFF128654),
    seriesFlow: Color(0xFF2A6FD6),
    seriesTemperature: Color(0xFFC8372D),
    seriesWeight: Color(0xFF9A6A00),
  );
}

class DialThemeScope extends InheritedWidget {
  final DialTheme theme;

  const DialThemeScope({super.key, required this.theme, required super.child});

  static DialTheme of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DialThemeScope>()?.theme ??
      DialTheme.darkGlass;

  @override
  bool updateShouldNotify(DialThemeScope oldWidget) =>
      oldWidget.theme.finish != theme.finish;
}
