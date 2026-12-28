import 'package:reaprime/src/localization/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const Key firmwareUploadProgressKey = Key('firmware-upload-progress');
const Key firmwareUploadPercentKey = Key('firmware-upload-percent');
const Key firmwareUploadEstimateKey = Key('firmware-upload-estimate');

enum FirmwareUploadPhase { waiting, uploading, verifying }

@immutable
final class FirmwareUploadEstimate {
  const FirmwareUploadEstimate._({
    required this.phase,
    required this.fraction,
    this.remaining,
  });

  static const FirmwareUploadEstimate waiting = FirmwareUploadEstimate._(
    phase: FirmwareUploadPhase.waiting,
    fraction: 0,
  );

  final FirmwareUploadPhase phase;
  final double fraction;
  final Duration? remaining;

  int get percent {
    if (fraction >= 1) return 100;
    final rounded = (fraction * 100).round();
    return rounded >= 100 ? 99 : rounded;
  }
}

final class FirmwareUploadProgress
    extends ValueNotifier<FirmwareUploadEstimate> {
  FirmwareUploadProgress({Duration Function()? elapsed})
    : _elapsed = elapsed ?? _startedStopwatch(),
      super(FirmwareUploadEstimate.waiting);

  static const Duration _measurableElapsed = Duration(seconds: 1);
  static const double _measurableGain = 0.01;

  final Duration Function() _elapsed;
  Duration? _firstElapsed;
  double _firstFraction = 0;
  double _reportedFraction = 0;

  static Duration Function() _startedStopwatch() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  void report(double fraction) {
    if (fraction.isNaN || fraction.isInfinite) return;
    if (fraction <= _reportedFraction || fraction > 1) return;
    final now = _elapsed();
    _reportedFraction = fraction;
    if (fraction >= 1) {
      value = const FirmwareUploadEstimate._(
        phase: FirmwareUploadPhase.verifying,
        fraction: 1,
      );
      return;
    }
    final first = _firstElapsed;
    if (first == null) {
      _firstElapsed = now;
      _firstFraction = fraction;
      value = FirmwareUploadEstimate._(
        phase: FirmwareUploadPhase.uploading,
        fraction: fraction,
      );
      return;
    }
    value = FirmwareUploadEstimate._(
      phase: FirmwareUploadPhase.uploading,
      fraction: fraction,
      remaining: _remaining(now - first, fraction),
    );
  }

  Duration? _remaining(Duration elapsed, double fraction) {
    final gained = fraction - _firstFraction;
    if (gained < _measurableGain || elapsed < _measurableElapsed) return null;
    final milliseconds = elapsed.inMilliseconds * (1.0 - fraction) / gained;
    return Duration(milliseconds: milliseconds.round());
  }
}

class FirmwareUploadProgressView extends StatelessWidget {
  const FirmwareUploadProgressView({
    super.key,
    required this.progress,
    this.waitingLabel = 'Waiting for the upload to start…',
  });

  final ValueListenable<FirmwareUploadEstimate> progress;
  final String waitingLabel;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    return ValueListenableBuilder<FirmwareUploadEstimate>(
      valueListenable: progress,
      builder: (context, estimate, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShadProgress(
            key: firmwareUploadProgressKey,
            value: estimate.fraction,
            semanticsValue: '${estimate.percent}%',
          ),
          const SizedBox(height: 12),
          Text('${estimate.percent}%', key: firmwareUploadPercentKey),
          const SizedBox(height: 8),
          Text(
            context.l10n.message(_label(estimate)),
            key: firmwareUploadEstimateKey,
            style: theme.textTheme.muted,
          ),
        ],
      ),
    );
  }

  String _label(FirmwareUploadEstimate estimate) {
    switch (estimate.phase) {
      case FirmwareUploadPhase.waiting:
        return waitingLabel;
      case FirmwareUploadPhase.uploading:
        final remaining = estimate.remaining;
        if (remaining == null) return 'Estimating…';
        return remaining.inSeconds < 60
            ? '${remaining.inSeconds}s remaining'
            : '${remaining.inMinutes}m ${remaining.inSeconds % 60}s remaining';
      case FirmwareUploadPhase.verifying:
        return 'Upload sent. Waiting for the machine to verify it.';
    }
  }
}
