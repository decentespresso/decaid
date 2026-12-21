import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/settings/settings_service.dart'
    show defaultPhotoFrameIntervalSeconds;
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/landscape_scenes.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/photo_frame_transition.dart';
import 'package:reaprime/src/tablet_ui/weather_atmosphere_layer.dart';
import 'package:reaprime/src/tablet_ui/weather_cinema_ribbon_view.dart';

export 'package:reaprime/src/tablet_ui/photo_frame_transition.dart';

const Duration ambientCrossfadeDuration = Duration(milliseconds: 900);
const Duration photoFramePrecacheLead = Duration(milliseconds: 1500);
const Duration weatherTapHoldDuration = Duration(minutes: 1);
const int photoFrameDecodeWidth = 1280;
const Color photoFrameBackdropColor = Color(0xFF0D1015);

const int photoFrameAmbientDecodeWidth = 32;

ImageProvider photoFrameImageProvider(String path) =>
    ResizeImage(FileImage(File(path)), width: photoFrameDecodeWidth);

ImageProvider photoFrameAmbientImageProvider(String path) =>
    ResizeImage(FileImage(File(path)), width: photoFrameAmbientDecodeWidth);

Rect containedPhotoRect(Size area, double aspectRatio) {
  final width = math.min(area.width, area.height * aspectRatio);
  final height = width / aspectRatio;
  return Rect.fromLTWH(
    (area.width - width) / 2,
    (area.height - height) / 2,
    width,
    height,
  );
}

@immutable
class AmbientHudLayout {
  static const double edgeInset = 28;
  static const double photoClearance = 12;
  static const double maxElementWidth = 200;
  static const double minElementWidth = 96;
  static const double fullBleedPillWidth = 420;

  final double clockMaxWidth;
  final double pillMaxWidth;
  final bool inMargins;

  const AmbientHudLayout({
    required this.clockMaxWidth,
    required this.pillMaxWidth,
    required this.inMargins,
  });

  static const fullBleed = AmbientHudLayout(
    clockMaxWidth: maxElementWidth,
    pillMaxWidth: fullBleedPillWidth,
    inMargins: false,
  );

  factory AmbientHudLayout.resolve({
    required Size screen,
    required BoxFit fit,
    double? photoAspectRatio,
  }) {
    if (fit != BoxFit.contain || photoAspectRatio == null) return fullBleed;
    final sideMargin = containedPhotoRect(screen, photoAspectRatio).left;
    final available = sideMargin - edgeInset - photoClearance;
    if (available < minElementWidth) return fullBleed;
    final width = math
        .min(maxElementWidth, available)
        .clamp(minElementWidth, maxElementWidth);
    return AmbientHudLayout(
      clockMaxWidth: width,
      pillMaxWidth: width,
      inMargins: true,
    );
  }
}

bool get _hidesSystemBars =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

void _enterScreensaverSystemUi() {
  if (!_hidesSystemBars) return;
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
}

void _restoreAppSystemUi() {
  if (!_hidesSystemBars) return;
  unawaited(
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: const [SystemUiOverlay.top],
    ),
  );
}

BoxFit photoFrameBoxFit(String fillMode) =>
    fillMode == 'fit' ? BoxFit.contain : BoxFit.cover;

class AmbientPhotoFrameView extends StatefulWidget {
  final GooglePhotosPickerService? photosService;
  final WeatherService? weatherService;
  final MachineReadiness readiness;
  final DateTime now;
  final VoidCallback onWake;
  final int intervalSeconds;
  final PhotoFrameTransition transition;
  final BoxFit fit;
  final bool weatherEnabled;

  const AmbientPhotoFrameView({
    super.key,
    required this.photosService,
    required this.weatherService,
    required this.readiness,
    required this.now,
    required this.onWake,
    this.intervalSeconds = defaultPhotoFrameIntervalSeconds,
    this.transition = PhotoFrameTransition.all,
    this.fit = BoxFit.cover,
    this.weatherEnabled = false,
  });

  @override
  State<AmbientPhotoFrameView> createState() => _AmbientPhotoFrameViewState();
}

class _AmbientPhotoFrameViewState extends State<AmbientPhotoFrameView>
    with SingleTickerProviderStateMixin {
  Timer? _sceneTimer;
  Timer? _precacheTimer;
  Timer? _weatherHoldTimer;
  int _sceneIndex = 0;
  bool _showingWeatherSlide = false;
  bool _lastShowingWeather = false;
  late final AnimationController _hudOpacity;
  WeatherAtmosphereResources? _atmosphere;
  final Set<WeatherArtMood> _decodedArt = {};
  String? _lastPhotoId;
  String? _scheduledFor;
  final Map<String, double> _aspectRatios = {};
  final Map<String, (ImageStream, ImageStreamListener)> _aspectProbes = {};

  Duration get _interval => Duration(seconds: widget.intervalSeconds);

  bool get _hasPhotos => widget.photosService?.currentPhoto != null;

  bool get _hasWeather => widget.weatherService?.snapshot != null;

  bool get _staysOnWeather =>
      widget.weatherEnabled && !_hasPhotos && _hasWeather;

  bool get _weatherHoldActive => _weatherHoldTimer != null;

  bool get _alternatesWithPhotos =>
      widget.weatherEnabled && _hasPhotos && _hasWeather;

  bool get _effectiveShowingWeather =>
      _showingWeatherSlide && widget.weatherEnabled && _hasWeather;

  WeatherAtmosphereResources _bakeAtmosphere() =>
      _atmosphere ??= WeatherAtmosphereResources();

  bool get _photosDriveTimer {
    final photos = widget.photosService;
    return photos != null &&
        photos.cachedPhotos.length >= 2 &&
        photos.autoAdvance;
  }

  @override
  void initState() {
    super.initState();
    _enterScreensaverSystemUi();
    _lastPhotoId = widget.photosService?.currentPhoto?.id;
    _showingWeatherSlide = _staysOnWeather;
    _lastShowingWeather = _effectiveShowingWeather;
    _hudOpacity = AnimationController(
      vsync: this,
      value: _lastShowingWeather ? 0.0 : 1.0,
    );
    widget.photosService?.addListener(_onPhotosChanged);
    widget.weatherService?.addListener(_onWeatherChanged);
    _syncSceneTimer();
    _schedulePrecache();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _probeCurrentAspect();
    if (widget.weatherEnabled) _precacheWeatherArt();
  }

  @override
  void didUpdateWidget(AmbientPhotoFrameView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final serviceChanged = oldWidget.photosService != widget.photosService;
    if (serviceChanged) {
      oldWidget.photosService?.removeListener(_onPhotosChanged);
      widget.photosService?.addListener(_onPhotosChanged);
      _lastPhotoId = widget.photosService?.currentPhoto?.id;
      _probeCurrentAspect();
    }
    if (oldWidget.weatherService != widget.weatherService) {
      oldWidget.weatherService?.removeListener(_onWeatherChanged);
      widget.weatherService?.addListener(_onWeatherChanged);
    }
    final weatherToggleChanged =
        oldWidget.weatherEnabled != widget.weatherEnabled;
    if (weatherToggleChanged) {
      _cancelWeatherHold();
      _showingWeatherSlide = _staysOnWeather;
    } else if (_staysOnWeather) {
      _cancelWeatherHold();
      _showingWeatherSlide = true;
    } else if (!widget.weatherEnabled) {
      _cancelWeatherHold();
      _showingWeatherSlide = false;
    }
    _syncHudVisibility(animate: true);
    if (serviceChanged ||
        weatherToggleChanged ||
        oldWidget.intervalSeconds != widget.intervalSeconds) {
      _cancelSceneTimer();
      _syncSceneTimer();
      _scheduledFor = null;
      _schedulePrecache();
    }
  }

  @override
  void dispose() {
    widget.photosService?.removeListener(_onPhotosChanged);
    widget.weatherService?.removeListener(_onWeatherChanged);
    _cancelSceneTimer();
    _precacheTimer?.cancel();
    _cancelWeatherHold();
    _hudOpacity.dispose();
    for (final (stream, listener) in _aspectProbes.values) {
      stream.removeListener(listener);
    }
    _aspectProbes.clear();
    _atmosphere?.dispose();
    _restoreAppSystemUi();
    super.dispose();
  }

  void _syncHudVisibility({required bool animate}) {
    final showing = _effectiveShowingWeather;
    if (showing == _lastShowingWeather) return;
    _lastShowingWeather = showing;
    final target = showing ? 0.0 : 1.0;
    if (!animate) {
      _hudOpacity.value = target;
      return;
    }
    if (showing) {
      unawaited(
        _hudOpacity.animateTo(
          0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        ),
      );
    } else {
      unawaited(
        _hudOpacity.animateTo(
          1,
          duration: widget.transition.duration,
          curve: const Interval(0.45, 1, curve: Curves.easeOut),
        ),
      );
    }
  }

  void _cancelWeatherHold() {
    _weatherHoldTimer?.cancel();
    _weatherHoldTimer = null;
  }

  void _openWeatherFromBadge() {
    if (!mounted || !widget.weatherEnabled || !_hasWeather) return;
    _cancelWeatherHold();
    _showingWeatherSlide = true;
    _precacheWeatherArt();
    if (!_staysOnWeather) {
      _weatherHoldTimer = Timer(weatherTapHoldDuration, _onWeatherHoldExpired);
    }
    _syncHudVisibility(animate: true);
    _syncSceneTimer();
    _scheduledFor = null;
    _schedulePrecache();
    setState(() {});
  }

  void _onWeatherHoldExpired() {
    _weatherHoldTimer = null;
    if (!mounted) return;
    if (_staysOnWeather) return;
    _showingWeatherSlide = false;
    _syncHudVisibility(animate: true);
    _syncSceneTimer();
    _scheduledFor = null;
    _schedulePrecache();
    setState(() {});
  }

  void _onWeatherChanged() {
    if (!mounted) return;
    if (!_hasWeather) {
      _cancelWeatherHold();
      _showingWeatherSlide = false;
    } else if (_staysOnWeather) {
      _cancelWeatherHold();
      _showingWeatherSlide = true;
    }
    _syncHudVisibility(animate: true);
    _syncSceneTimer();
    if (widget.weatherEnabled) _precacheWeatherArt();
    setState(() {});
  }

  void _onPhotosChanged() {
    if (!mounted) return;
    final nextPhotoId = widget.photosService?.currentPhoto?.id;
    final photoChanged = nextPhotoId != _lastPhotoId;
    _lastPhotoId = nextPhotoId;
    if (_staysOnWeather) {
      _cancelWeatherHold();
      _showingWeatherSlide = true;
    } else if (!widget.weatherEnabled) {
      _cancelWeatherHold();
      _showingWeatherSlide = false;
    } else if (!_weatherHoldActive && photoChanged && _photosDriveTimer) {
      _advanceWeatherCycle(advanceScene: false);
    }
    _syncHudVisibility(animate: true);
    _syncSceneTimer();
    _schedulePrecache();
    _probeCurrentAspect();
    setState(() {});
  }

  void _advanceWeatherCycle({required bool advanceScene}) {
    if (_staysOnWeather) {
      _showingWeatherSlide = true;
      _precacheWeatherArt();
      return;
    }
    if (_alternatesWithPhotos) {
      _showingWeatherSlide = !_showingWeatherSlide;
      if (_showingWeatherSlide) _precacheWeatherArt();
      return;
    }
    _showingWeatherSlide = false;
    if (advanceScene && !_hasPhotos) {
      _sceneIndex = (_sceneIndex + 1) % LandscapeScene.values.length;
    }
  }

  void _probeCurrentAspect() {
    final photo = widget.photosService?.currentPhoto;
    if (photo != null) _probeAspect(photo.localPath);
  }

  void _probeAspect(String path) {
    if (_aspectRatios.containsKey(path) || _aspectProbes.containsKey(path)) {
      return;
    }
    final stream = photoFrameImageProvider(path)
        .resolve(createLocalImageConfiguration(context));
    var resolvingSynchronously = true;
    late final ImageStreamListener listener;
    void finish() {
      stream.removeListener(listener);
      _aspectProbes.remove(path);
    }

    listener = ImageStreamListener((info, _) {
      final image = info.image;
      final ratio = image.height == 0 ? null : image.width / image.height;
      info.dispose();
      finish();
      if (ratio == null || !mounted) return;
      if (resolvingSynchronously) {
        _aspectRatios[path] = ratio;
      } else {
        setState(() => _aspectRatios[path] = ratio);
      }
    }, onError: (_, _) => finish());
    _aspectProbes[path] = (stream, listener);
    stream.addListener(listener);
    resolvingSynchronously = false;
  }

  void _cancelSceneTimer() {
    _sceneTimer?.cancel();
    _sceneTimer = null;
  }

  void _syncSceneTimer() {
    final paused = widget.photosService?.isPaused ?? false;
    final needsWeatherOnSinglePhoto =
        _alternatesWithPhotos && !_photosDriveTimer;
    final needsTimer =
        !paused &&
        !_staysOnWeather &&
        !_weatherHoldActive &&
        (!_hasPhotos || needsWeatherOnSinglePhoto);
    if (!needsTimer) {
      _cancelSceneTimer();
      return;
    }
    if (_sceneTimer != null) return;
    _sceneTimer = Timer.periodic(_interval, (_) {
      if (!mounted) return;
      setState(() {
        _advanceWeatherCycle(advanceScene: true);
        _syncHudVisibility(animate: true);
      });
    });
  }

  void _precacheWeatherArt() {
    if (!mounted) return;
    final snapshot = widget.weatherService?.snapshot;
    if (snapshot == null) return;
    _bakeAtmosphere();
    final mood = WeatherArtMood.fromSnapshot(snapshot);
    unawaited(_decodeWeatherArt(mood));
  }

  Future<void> _decodeWeatherArt(WeatherArtMood mood) async {
    await Future.wait([
      for (final provider in [
        weatherArtImageProvider(mood),
        weatherArtTintImageProvider(mood),
      ])
        precacheImage(
          provider,
          context,
          onError: (_, _) {},
        ).catchError((Object _) {}),
    ]);
    _decodedArt.add(mood);
  }

  void _schedulePrecache() {
    final current = _showingWeatherSlide
        ? 'weather'
        : widget.photosService?.currentPhoto?.id;
    if (current == _scheduledFor) return;
    _scheduledFor = current;
    _precacheTimer?.cancel();
    _precacheTimer = null;
    if (current == null) return;
    final leadDuration = _weatherHoldActive
        ? weatherTapHoldDuration
        : _interval;
    final lead = leadDuration - photoFramePrecacheLead;
    _precacheTimer = Timer(
      lead.isNegative ? Duration.zero : lead,
      _precacheUpcoming,
    );
  }

  void _precacheUpcoming() {
    if (!mounted) return;
    if (!_showingWeatherSlide && _alternatesWithPhotos) {
      _precacheWeatherArt();
      return;
    }
    final upcoming = widget.photosService?.upcomingPhoto;
    if (upcoming == null) return;
    for (final provider in [
      photoFrameImageProvider(upcoming.localPath),
      if (widget.fit == BoxFit.contain)
        photoFrameAmbientImageProvider(upcoming.localPath),
    ]) {
      unawaited(
        precacheImage(
          provider,
          context,
          onError: (_, _) {},
        ).catchError((Object _) {}),
      );
    }
    _probeAspect(upcoming.localPath);
  }

  @override
  Widget build(BuildContext context) {
    final showingWeather = _effectiveShowingWeather;
    final slide = _currentSlide(showingWeather: showingWeather);
    final photo = widget.photosService?.currentPhoto;
    final layout = AmbientHudLayout.resolve(
      screen: MediaQuery.sizeOf(context),
      fit: widget.fit,
      photoAspectRatio: photo == null ? null : _aspectRatios[photo.localPath],
    );
    return GestureDetector(
      key: const Key('ambient-photo-frame'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onWake,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PhotoFrameTransitionStage(
            transition: widget.transition,
            fit: widget.fit,
            allowDrift: !showingWeather,
            holdWhileEntering: slide.readyToFlatten,
            displayDuration: _interval,
            slideKey: slide.key,
            child: slide.child,
          ),
          AnimatedBuilder(
            animation: _hudOpacity,
            builder: (context, child) {
              if (showingWeather && _hudOpacity.value == 0) {
                return const SizedBox.shrink();
              }
              return IgnorePointer(
                ignoring: showingWeather,
                child: FadeTransition(opacity: _hudOpacity, child: child),
              );
            },
            child: RepaintBoundary(
              key: const Key('ambient-hud'),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (!layout.inMargins) ...const [
                    _LegibilityScrim(),
                    _CornerLegibilityGradient(),
                  ],
                  Positioned(
                    left: AmbientHudLayout.edgeInset,
                    top: 48,
                    child: _buildClock(layout.clockMaxWidth),
                  ),
                  Positioned(
                    left: AmbientHudLayout.edgeInset,
                    bottom: 24,
                    child: _buildWeatherBadge(layout),
                  ),
                  Positioned(
                    right: AmbientHudLayout.edgeInset,
                    bottom: 24,
                    child: _AmbientPill(
                      key: const Key('ambient-readiness'),
                      maxWidth: layout.pillMaxWidth,
                      leading: StatusDot(color: _readinessColor(), size: 8),
                      label: _readinessLabel(),
                      semanticsLabel: widget.readiness.label,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  ({String key, Widget child, bool readyToFlatten}) _currentSlide({
    required bool showingWeather,
  }) {
    final snapshot = widget.weatherService?.snapshot;
    if (showingWeather && snapshot != null) {
      final mood = WeatherArtMood.fromSnapshot(snapshot);
      return (
        key: 'weather-${mood.name}',
        readyToFlatten: _decodedArt.contains(mood),
        child: WeatherCinemaRibbonView(
          snapshot: snapshot,
          readiness: widget.readiness,
          now: widget.now,
          atmosphere: _bakeAtmosphere(),
        ),
      );
    }
    final photo = widget.photosService?.currentPhoto;
    final scene = LandscapeScene.values[_sceneIndex];
    if (photo == null) {
      return (
        key: 'scene-${scene.name}',
        readyToFlatten: false,
        child: LandscapeSceneView(scene),
      );
    }
    final sharp = Image(
      key: const Key('ambient-photo-image'),
      image: photoFrameImageProvider(photo.localPath),
      fit: widget.fit,
      alignment: Alignment.center,
      gaplessPlayback: true,
      filterQuality: FilterQuality.low,
      errorBuilder: (context, error, stackTrace) => LandscapeSceneView(scene),
    );
    if (widget.fit != BoxFit.contain) {
      return (key: 'photo-${photo.id}', readyToFlatten: false, child: sharp);
    }
    return (
      key: 'photo-${photo.id}',
      readyToFlatten: false,
      child: _AmbientFittedPhoto(
        path: photo.localPath,
        aspectRatio: _aspectRatios[photo.localPath],
        sharp: sharp,
      ),
    );
  }

  String _readinessLabel() =>
      widget.readiness.kind == MachineReadinessKind.disconnected
      ? 'Disconnected'
      : widget.readiness.label;

  Widget _buildClock(double maxWidth) {
    final use24Hour = use24HourClock(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final longDate = formatLongDate(widget.now);
    final date =
        _fitsOnOneLine(longDate, _AmbientText.date, maxWidth, textScaler)
        ? longDate
        : formatShortDate(widget.now);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Column(
        key: const Key('ambient-clock'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  formatClockTime(widget.now, use24Hour: use24Hour),
                  style: _AmbientText.clock,
                ),
                if (!use24Hour) ...[
                  const SizedBox(width: 6),
                  Text(
                    formatMeridiem(widget.now),
                    style: _AmbientText.meridiem,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            date,
            key: const Key('ambient-date'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _AmbientText.date,
          ),
        ],
      ),
    );
  }

  Widget _buildWeatherBadge(AmbientHudLayout layout) {
    final service = widget.weatherService;
    if (service == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final snapshot = service.snapshot;
        if (snapshot == null) return const SizedBox.shrink();
        final temperature = formatTemperature(snapshot.temperature);
        final full = '$temperature ${snapshot.conditionLabel}';
        final label =
            !layout.inMargins ||
                _fitsOnOneLine(
                  full,
                  _AmbientText.pill,
                  _AmbientPill.labelWidth(layout.pillMaxWidth),
                  MediaQuery.textScalerOf(context),
                )
            ? full
            : temperature;
        final pill = _AmbientPill(
          key: const Key('ambient-weather'),
          maxWidth: layout.pillMaxWidth,
          leading: Icon(
            weatherIconData(snapshot.condition.icon),
            color: Colors.white,
            size: _AmbientPill.iconSize,
          ),
          label: label,
        );
        if (!widget.weatherEnabled) return pill;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _openWeatherFromBadge,
          child: pill,
        );
      },
    );
  }

  Color _readinessColor() => switch (widget.readiness.kind) {
    MachineReadinessKind.ready => const Color(0xFF8AF4B6),
    MachineReadinessKind.warmingUp => const Color(0xFFFFC371),
    MachineReadinessKind.refillWater ||
    MachineReadinessKind.attention => const Color(0xFFFF8A6B),
    _ => const Color(0xFFC9CED6),
  };
}

bool _fitsOnOneLine(
  String text,
  TextStyle style,
  double maxWidth,
  TextScaler textScaler,
) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: 1,
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
  )..layout();
  final fits = painter.width <= maxWidth;
  painter.dispose();
  return fits;
}

const List<Shadow> _textShadow = [
  Shadow(color: Color(0x66000000), offset: Offset(0, 1)),
];

abstract final class _AmbientText {
  static const clock = TextStyle(
    color: Colors.white,
    fontFamily: dialFontFamily,
    fontSize: 74,
    height: 1,
    fontWeight: FontWeight.w400,
    letterSpacing: -1.2,
    fontFeatures: tabularFigures,
    shadows: _textShadow,
  );
  static const meridiem = TextStyle(
    color: Colors.white,
    fontFamily: dialFontFamily,
    fontSize: 18,
    height: 1,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.8,
    shadows: _textShadow,
  );
  static final date = TextStyle(
    color: Colors.white.withValues(alpha: 0.85),
    fontFamily: dialFontFamily,
    fontSize: 17,
    height: 1.2,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.2,
    shadows: _textShadow,
  );
  static const pill = TextStyle(
    color: Colors.white,
    fontFamily: dialFontFamily,
    fontSize: 15,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.2,
  );
}

class _AmbientFittedPhoto extends StatelessWidget {
  static const Color scrim = Color(0x6B000000);
  static const Color edgeShade = Color(0x38000000);
  static const double edgeWidth = 12;

  final String path;
  final double? aspectRatio;
  final Widget sharp;

  const _AmbientFittedPhoto({
    required this.path,
    required this.aspectRatio,
    required this.sharp,
  });

  @override
  Widget build(BuildContext context) {
    final ratio = aspectRatio;
    return Stack(
      fit: StackFit.expand,
      children: [
        Image(
          key: const Key('ambient-photo-backdrop'),
          image: photoFrameAmbientImageProvider(path),
          fit: BoxFit.cover,
          alignment: Alignment.center,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) => const SizedBox.shrink(),
        ),
        const ColoredBox(key: Key('ambient-photo-scrim'), color: scrim),
        const DecoratedBox(
          key: Key('ambient-photo-vignette'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              stops: [0, 0.28, 0.72, 1],
              colors: [
                Color(0x33000000),
                Color(0x00000000),
                Color(0x00000000),
                Color(0x33000000),
              ],
            ),
          ),
        ),
        if (ratio != null)
          LayoutBuilder(
            builder: (context, constraints) =>
                _edgeShades(containedPhotoRect(constraints.biggest, ratio)),
          ),
        sharp,
      ],
    );
  }

  Widget _edgeShades(Rect photo) {
    Widget shade(Alignment towardPhoto, Alignment outward) => DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: towardPhoto,
          end: outward,
          colors: const [edgeShade, Color(0x00000000)],
        ),
      ),
    );
    final pillarboxed = photo.left >= 0.5;
    final letterboxed = photo.top >= 0.5;
    return Stack(
      key: const Key('ambient-photo-edges'),
      children: [
        if (pillarboxed) ...[
          Positioned(
            left: photo.left - edgeWidth,
            top: photo.top,
            width: edgeWidth,
            height: photo.height,
            child: shade(Alignment.centerRight, Alignment.centerLeft),
          ),
          Positioned(
            left: photo.right,
            top: photo.top,
            width: edgeWidth,
            height: photo.height,
            child: shade(Alignment.centerLeft, Alignment.centerRight),
          ),
        ],
        if (letterboxed) ...[
          Positioned(
            left: photo.left,
            top: photo.top - edgeWidth,
            width: photo.width,
            height: edgeWidth,
            child: shade(Alignment.bottomCenter, Alignment.topCenter),
          ),
          Positioned(
            left: photo.left,
            top: photo.bottom,
            width: photo.width,
            height: edgeWidth,
            child: shade(Alignment.topCenter, Alignment.bottomCenter),
          ),
        ],
      ],
    );
  }
}

class _LegibilityScrim extends StatelessWidget {
  const _LegibilityScrim();

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      key: Key('ambient-legibility-scrim'),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x5E030815),
              Color(0x00030815),
              Color(0x00030815),
              Color(0x4D030815),
            ],
            stops: [0, 0.6, 0.72, 1],
          ),
        ),
      ),
    );
  }
}

class _CornerLegibilityGradient extends StatelessWidget {
  static const double widthFactor = 0.37;
  static const double heightFactor = 0.42;
  static const Color shade = Color(0x61000000);

  const _CornerLegibilityGradient();

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      child: Align(
        alignment: Alignment.topLeft,
        child: FractionallySizedBox(
          key: Key('ambient-corner-legibility'),
          widthFactor: widthFactor,
          heightFactor: heightFactor,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.topLeft,
                radius: 1,
                colors: [shade, Color(0x00000000)],
                transform: _StretchToBoxWidth(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StretchToBoxWidth extends GradientTransform {
  const _StretchToBoxWidth();

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) {
    if (bounds.height <= 0) return Matrix4.identity();
    return Matrix4.translationValues(bounds.left, bounds.top, 0)
      ..scaleByDouble(bounds.width / bounds.height, 1, 1, 1)
      ..translateByDouble(-bounds.left, -bounds.top, 0, 1);
  }
}

class _AmbientPill extends StatelessWidget {
  static const double height = 40;
  static const double horizontalPadding = 14;
  static const double iconSize = 19;
  static const double gap = 8;
  static const double borderWidth = 1;

  static double labelWidth(double maxWidth) =>
      maxWidth - 2 * (horizontalPadding + borderWidth) - iconSize - gap;

  final Widget leading;
  final String label;
  final String? semanticsLabel;
  final double maxWidth;

  const _AmbientPill({
    super.key,
    required this.leading,
    required this.label,
    required this.maxWidth,
    this.semanticsLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: horizontalPadding),
      decoration: BoxDecoration(
        color: const Color(0x660C1016),
        borderRadius: BorderRadius.circular(height / 2),
        border: Border.all(color: const Color(0x29FFFFFF), width: borderWidth),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          leading,
          const SizedBox(width: gap),
          Flexible(
            child: Text(
              label,
              semanticsLabel: semanticsLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _AmbientText.pill,
            ),
          ),
        ],
      ),
    );
  }
}

class PhotoFrameTransitionStage extends StatefulWidget {
  final PhotoFrameTransition transition;
  final BoxFit fit;
  final bool allowDrift;
  final bool holdWhileEntering;
  final Duration displayDuration;
  final String slideKey;
  final Widget child;

  const PhotoFrameTransitionStage({
    super.key,
    required this.transition,
    this.fit = BoxFit.cover,
    this.allowDrift = true,
    this.holdWhileEntering = false,
    required this.displayDuration,
    required this.slideKey,
    required this.child,
  });

  @override
  State<PhotoFrameTransitionStage> createState() =>
      _PhotoFrameTransitionStageState();
}

class _Slide {
  final String key;
  final GlobalKey contentKey;
  final SnapshotController snapshot;
  final Widget child;
  final int panDirection;
  final bool drifts;
  final double frozenDrift;

  const _Slide({
    required this.key,
    required this.contentKey,
    required this.snapshot,
    required this.child,
    required this.panDirection,
    required this.drifts,
    this.frozenDrift = 0,
  });

  _Slide frozenAt(double drift) => _Slide(
    key: key,
    contentKey: contentKey,
    snapshot: snapshot,
    child: child,
    panDirection: panDirection,
    drifts: drifts,
    frozenDrift: drift,
  );

  _Slide withChild(Widget next) => _Slide(
    key: key,
    contentKey: contentKey,
    snapshot: snapshot,
    child: next,
    panDirection: panDirection,
    drifts: drifts,
    frozenDrift: frozenDrift,
  );

  _Slide withDrift(bool next) => _Slide(
    key: key,
    contentKey: contentKey,
    snapshot: snapshot,
    child: child,
    panDirection: panDirection,
    drifts: next,
    frozenDrift: frozenDrift,
  );
}

const Curve _fastStart = Interval(0.12, 1, curve: Curves.easeOutCubic);

class _PhotoFrameTransitionStageState extends State<PhotoFrameTransitionStage>
    with TickerProviderStateMixin {
  int _swaps = 0;
  late PhotoFrameTransition _style = widget.transition.styleForSwap(0);
  late final AnimationController _transition = AnimationController(
    vsync: this,
    duration: _style.duration,
    value: 1,
  )..addStatusListener(_onTransitionStatus);
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: _driftDuration,
  );
  late _Slide _current = _Slide(
    key: widget.slideKey,
    contentKey: GlobalKey(),
    snapshot: SnapshotController(),
    child: widget.child,
    panDirection: 1,
    drifts: _usesDrift,
  );
  _Slide? _outgoing;

  bool get _usesDrift =>
      widget.allowDrift && _style == PhotoFrameTransition.kenBurns;

  Duration get _driftDuration => widget.displayDuration + _style.duration;

  @override
  void initState() {
    super.initState();
    if (_usesDrift) _drift.forward();
  }

  @override
  void didUpdateWidget(PhotoFrameTransitionStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final transitionChanged = oldWidget.transition != widget.transition;
    if (transitionChanged) {
      _swaps = 0;
      _style = widget.transition.styleForSwap(0);
    }
    if (widget.slideKey != _current.key) {
      _style = widget.transition.styleForSwap(_swaps++);
      _transition.duration = _style.duration;
      _drift.duration = _driftDuration;
      _outgoing?.snapshot.dispose();
      _current.snapshot.allowSnapshotting = true;
      _outgoing = _current.frozenAt(_drift.value);
      _current = _Slide(
        key: widget.slideKey,
        contentKey: GlobalKey(),
        snapshot: SnapshotController(
          allowSnapshotting: widget.holdWhileEntering,
        ),
        child: widget.child,
        panDirection: -_current.panDirection,
        drifts: _usesDrift,
      );
      _transition.forward(from: 0);
      if (_usesDrift) {
        _drift.forward(from: 0);
      } else {
        _drift.value = 0;
      }
    } else {
      _transition.duration = _style.duration;
      _drift.duration = _driftDuration;
      _current = _current.withChild(widget.child);
      if (transitionChanged || oldWidget.allowDrift != widget.allowDrift) {
        _current = _current.withDrift(_usesDrift);
        if (_usesDrift) {
          _drift.forward(from: 0);
        } else {
          _drift.value = 0;
        }
      }
    }
  }

  @override
  void dispose() {
    _transition.dispose();
    _drift.dispose();
    _outgoing?.snapshot.dispose();
    _current.snapshot.dispose();
    super.dispose();
  }

  void _onTransitionStatus(AnimationStatus status) {
    final outgoing = _outgoing;
    if (status != AnimationStatus.completed || outgoing == null || !mounted) {
      return;
    }
    outgoing.snapshot.dispose();
    _current.snapshot.allowSnapshotting = false;
    setState(() => _outgoing = null);
  }

  Animation<double> _eased(Curve curve, {double from = 0, double to = 1}) =>
      _transition.drive(
        Tween<double>(begin: from, end: to).chain(CurveTween(curve: curve)),
      );

  Animation<Offset> _slid(Curve curve, Offset from, Offset to) =>
      _transition.drive(
        Tween<Offset>(begin: from, end: to).chain(CurveTween(curve: curve)),
      );

  @override
  Widget build(BuildContext context) {
    final outgoing = _outgoing;
    return ClipRect(
      child: ColoredBox(
        color: photoFrameBackdropColor,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (outgoing != null)
              RepaintBoundary(
                key: ValueKey('photo-frame-out-${outgoing.key}'),
                child: _decorateOutgoing(_content(outgoing, outgoing: true)),
              ),
            RepaintBoundary(
              key: ValueKey('photo-frame-in-${_current.key}'),
              child: _decorateIncoming(_content(_current, outgoing: false)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(_Slide slide, {required bool outgoing}) {
    final framed = widget.fit == BoxFit.cover
        ? slide.child
        : ColoredBox(color: photoFrameBackdropColor, child: slide.child);
    final layer = RepaintBoundary(
      key: slide.contentKey,
      child: SnapshotWidget(
        controller: slide.snapshot,
        mode: SnapshotMode.permissive,
        autoresize: true,
        child: TickerMode(
          enabled: !slide.snapshot.allowSnapshotting,
          child: SizedBox.expand(key: ValueKey(slide.key), child: framed),
        ),
      ),
    );
    if (!slide.drifts) return layer;
    final drift = outgoing
        ? AlwaysStoppedAnimation<double>(slide.frozenDrift)
        : _drift;
    return ScaleTransition(
      scale: drift.drive(Tween<double>(begin: 1, end: 1.07)),
      child: SlideTransition(
        position: drift.drive(
          Tween<Offset>(
            begin: Offset.zero,
            end: Offset(0.015 * slide.panDirection, 0),
          ),
        ),
        child: layer,
      ),
    );
  }

  Widget _decorateIncoming(Widget child) => switch (_style) {
    PhotoFrameTransition.all ||
    PhotoFrameTransition.crossfade ||
    PhotoFrameTransition.kenBurns => FadeTransition(
      opacity: _eased(Curves.easeInOut),
      child: child,
    ),
    PhotoFrameTransition.dipToBlack => FadeTransition(
      opacity: _eased(const Interval(0.52, 1, curve: Curves.easeInOut)),
      child: child,
    ),
    PhotoFrameTransition.smoothSlide => SlideTransition(
      position: _slid(_fastStart, const Offset(0.18, 0), Offset.zero),
      child: FadeTransition(opacity: _eased(_fastStart), child: child),
    ),
    PhotoFrameTransition.zoomDissolve => ScaleTransition(
      scale: _eased(Curves.easeInOutCubic, from: 0.95),
      child: FadeTransition(
        opacity: _eased(Curves.easeInOutCubic),
        child: child,
      ),
    ),
    PhotoFrameTransition.cardCover => SlideTransition(
      position: _slid(_fastStart, const Offset(1, 0), Offset.zero),
      child: child,
    ),
  };

  Widget _decorateOutgoing(Widget child) => switch (_style) {
    PhotoFrameTransition.all ||
    PhotoFrameTransition.crossfade ||
    PhotoFrameTransition.kenBurns => child,
    PhotoFrameTransition.dipToBlack => FadeTransition(
      opacity: _eased(
        const Interval(0, 0.48, curve: Curves.easeInOut),
        from: 1,
        to: 0,
      ),
      child: child,
    ),
    PhotoFrameTransition.smoothSlide => SlideTransition(
      position: _slid(_fastStart, Offset.zero, const Offset(-0.12, 0)),
      child: FadeTransition(
        opacity: _eased(_fastStart, from: 1, to: 0),
        child: child,
      ),
    ),
    PhotoFrameTransition.zoomDissolve => ScaleTransition(
      scale: _eased(Curves.easeInOutCubic, from: 1, to: 1.06),
      child: FadeTransition(
        opacity: _eased(Curves.easeInOutCubic, from: 1, to: 0),
        child: child,
      ),
    ),
    PhotoFrameTransition.cardCover => FadeTransition(
      opacity: _eased(_fastStart, from: 1, to: 0.72),
      child: child,
    ),
  };
}
