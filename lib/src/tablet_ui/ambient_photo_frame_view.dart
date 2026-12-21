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

export 'package:reaprime/src/tablet_ui/photo_frame_transition.dart';

const Duration ambientCrossfadeDuration = Duration(milliseconds: 900);
const Duration photoFramePrecacheLead = Duration(milliseconds: 1500);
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
  });

  @override
  State<AmbientPhotoFrameView> createState() => _AmbientPhotoFrameViewState();
}

class _AmbientPhotoFrameViewState extends State<AmbientPhotoFrameView> {
  Timer? _sceneTimer;
  Timer? _precacheTimer;
  int _sceneIndex = 0;
  String? _scheduledFor;
  final Map<String, double> _aspectRatios = {};
  final Map<String, (ImageStream, ImageStreamListener)> _aspectProbes = {};

  Duration get _interval => Duration(seconds: widget.intervalSeconds);

  @override
  void initState() {
    super.initState();
    _enterScreensaverSystemUi();
    widget.photosService?.addListener(_onPhotosChanged);
    _syncSceneTimer();
    _schedulePrecache();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _probeCurrentAspect();
  }

  @override
  void didUpdateWidget(AmbientPhotoFrameView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final serviceChanged = oldWidget.photosService != widget.photosService;
    if (serviceChanged) {
      oldWidget.photosService?.removeListener(_onPhotosChanged);
      widget.photosService?.addListener(_onPhotosChanged);
      _probeCurrentAspect();
    }
    if (serviceChanged || oldWidget.intervalSeconds != widget.intervalSeconds) {
      _cancelSceneTimer();
      _syncSceneTimer();
      _scheduledFor = null;
      _schedulePrecache();
    }
  }

  @override
  void dispose() {
    widget.photosService?.removeListener(_onPhotosChanged);
    _cancelSceneTimer();
    _precacheTimer?.cancel();
    for (final (stream, listener) in _aspectProbes.values) {
      stream.removeListener(listener);
    }
    _aspectProbes.clear();
    _restoreAppSystemUi();
    super.dispose();
  }

  bool get _hasPhotos => widget.photosService?.currentPhoto != null;

  void _onPhotosChanged() {
    if (!mounted) return;
    _syncSceneTimer();
    _schedulePrecache();
    _probeCurrentAspect();
    setState(() {});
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
    if (_hasPhotos || paused) {
      _cancelSceneTimer();
      return;
    }
    if (_sceneTimer != null) return;
    _sceneTimer = Timer.periodic(_interval, (_) {
      if (!mounted) return;
      setState(
        () => _sceneIndex = (_sceneIndex + 1) % LandscapeScene.values.length,
      );
    });
  }

  void _schedulePrecache() {
    final current = widget.photosService?.currentPhoto?.id;
    if (current == _scheduledFor) return;
    _scheduledFor = current;
    _precacheTimer?.cancel();
    _precacheTimer = null;
    if (current == null) return;
    final lead = _interval - photoFramePrecacheLead;
    _precacheTimer = Timer(
      lead.isNegative ? Duration.zero : lead,
      _precacheUpcoming,
    );
  }

  void _precacheUpcoming() {
    if (!mounted) return;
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
    final slide = _currentSlide();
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
            displayDuration: _interval,
            slideKey: slide.key,
            child: slide.child,
          ),
          RepaintBoundary(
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
        ],
      ),
    );
  }

  ({String key, Widget child}) _currentSlide() {
    final photo = widget.photosService?.currentPhoto;
    final scene = LandscapeScene.values[_sceneIndex];
    if (photo == null) {
      return (key: 'scene-${scene.name}', child: LandscapeSceneView(scene));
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
      return (key: 'photo-${photo.id}', child: sharp);
    }
    return (
      key: 'photo-${photo.id}',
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
        return _AmbientPill(
          key: const Key('ambient-weather'),
          maxWidth: layout.pillMaxWidth,
          leading: Icon(
            weatherIconData(snapshot.condition.icon),
            color: Colors.white,
            size: _AmbientPill.iconSize,
          ),
          label: label,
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
  final Duration displayDuration;
  final String slideKey;
  final Widget child;

  const PhotoFrameTransitionStage({
    super.key,
    required this.transition,
    this.fit = BoxFit.cover,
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
  final Widget child;
  final int panDirection;
  final bool drifts;
  final double frozenDrift;

  const _Slide({
    required this.key,
    required this.child,
    required this.panDirection,
    required this.drifts,
    this.frozenDrift = 0,
  });

  _Slide frozenAt(double drift) => _Slide(
    key: key,
    child: child,
    panDirection: panDirection,
    drifts: drifts,
    frozenDrift: drift,
  );

  _Slide withChild(Widget next) => _Slide(
    key: key,
    child: next,
    panDirection: panDirection,
    drifts: drifts,
    frozenDrift: frozenDrift,
  );

  _Slide withDrift(bool next) => _Slide(
    key: key,
    child: child,
    panDirection: panDirection,
    drifts: next,
    frozenDrift: frozenDrift,
  );
}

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
    child: widget.child,
    panDirection: 1,
    drifts: _usesDrift,
  );
  _Slide? _outgoing;

  bool get _usesDrift => _style == PhotoFrameTransition.kenBurns;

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
      _outgoing = _current.frozenAt(_drift.value);
      _current = _Slide(
        key: widget.slideKey,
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
      if (transitionChanged) {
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
    super.dispose();
  }

  void _onTransitionStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _outgoing != null && mounted) {
      setState(() => _outgoing = null);
    }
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
      child: SizedBox.expand(key: ValueKey(slide.key), child: framed),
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
      position: _slid(Curves.easeOutCubic, const Offset(0.18, 0), Offset.zero),
      child: FadeTransition(opacity: _eased(Curves.easeOutCubic), child: child),
    ),
    PhotoFrameTransition.zoomDissolve => ScaleTransition(
      scale: _eased(Curves.easeInOutCubic, from: 0.95),
      child: FadeTransition(
        opacity: _eased(Curves.easeInOutCubic),
        child: child,
      ),
    ),
    PhotoFrameTransition.cardCover => SlideTransition(
      position: _slid(Curves.easeOutCubic, const Offset(1, 0), Offset.zero),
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
      position: _slid(Curves.easeOutCubic, Offset.zero, const Offset(-0.12, 0)),
      child: FadeTransition(
        opacity: _eased(Curves.easeOutCubic, from: 1, to: 0),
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
      opacity: _eased(Curves.easeOutCubic, from: 1, to: 0.72),
      child: child,
    ),
  };
}
