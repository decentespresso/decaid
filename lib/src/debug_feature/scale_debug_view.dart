import 'package:flutter/material.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:shadcn_ui/shadcn_ui.dart' hide Scale;

class ScaleDebugView extends StatefulWidget {
  final Scale scale;
  final ScaleController? scaleController;

  const ScaleDebugView({super.key, required this.scale, this.scaleController});

  @override
  State<ScaleDebugView> createState() => _ScaleDebugViewState();
}

class _ScaleDebugViewState extends State<ScaleDebugView> {
  var _lastDate = DateTime.now();
  Object? _connectError;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  Future<void> _runCommand(Future<void> Function() command) async {
    try {
      await command();
    } catch (error) {
      if (mounted) setState(() => _connectError = error);
    }
  }

  Future<void> _connect() async {
    if (mounted) setState(() => _connectError = null);
    try {
      final controller = widget.scaleController;
      if (controller == null) {
        await widget.scale.onConnect();
      } else {
        await controller.connectAddressedScale(widget.scale);
      }
      if (widget.scale case final ScaleSnapshotHandoff handoff) {
        handoff.activateSnapshots();
      }
    } catch (error) {
      if (mounted) setState(() => _connectError = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.scaleDebug),
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          ShadButton.destructive(
            size: ShadButtonSize.sm,
            child: Text(context.l10n.disconnect),
            onPressed: () async {
              final controller = widget.scaleController;
              if (controller == null) {
                await widget.scale.disconnect();
              } else {
                await controller.disconnectAddressedScale(widget.scale);
              }
              if (!context.mounted) return;
              Navigator.of(context).pop();
            },
          ),
        ],
      ),
      body: _connectError == null
          ? StreamBuilder<ScaleSnapshot>(
              stream: widget.scale.currentSnapshot,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.active) {
                  final diff =
                      snapshot.data?.timestamp.difference(_lastDate) ??
                      Duration.zero;
                  _lastDate = snapshot.data?.timestamp ?? DateTime.now();
                  return _buildActiveView(theme, snapshot.data!, diff);
                } else if (snapshot.connectionState ==
                    ConnectionState.waiting) {
                  return Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          context.l10n.connecting2,
                          style: theme.textTheme.muted,
                        ),
                      ],
                    ),
                  );
                }
                return Center(
                  child: Text(
                    context.l10n.waitingForData,
                    style: theme.textTheme.muted,
                  ),
                );
              },
            )
          : Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(context.l10n.unableToConnectToScale),
                  const SizedBox(height: 12),
                  ShadButton(
                    onPressed: _connect,
                    child: Text(context.l10n.retry),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildActiveView(
    ShadThemeData theme,
    ScaleSnapshot data,
    Duration diff,
  ) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                data.weight.toStringAsFixed(1),
                style: theme.textTheme.h1.copyWith(fontWeight: FontWeight.bold),
              ),
              Text(context.l10n.unitGrams, style: theme.textTheme.muted),
            ],
          ),
        ),
        const SizedBox(height: 12),

        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              context.l10n.battery(data.batteryLevel ?? '--'),
              style: theme.textTheme.muted,
            ),
            const SizedBox(width: 16),
            Text(
              context.l10n.msAgo(diff.inMilliseconds),
              style: theme.textTheme.muted,
            ),
          ],
        ),
        const SizedBox(height: 20),

        ShadButton(
          child: Text(context.l10n.tare),
          onPressed: () async {
            try {
              final controller = widget.scaleController;
              if (controller == null) {
                await widget.scale.tare();
              } else {
                await controller.tareAddressedScale(widget.scale);
              }
            } catch (error) {
              if (mounted) setState(() => _connectError = error);
            }
          },
        ),
        const SizedBox(height: 16),

        Row(
          children: [
            Expanded(
              child: ShadButton.outline(
                child: Text(context.l10n.wake),
                onPressed: () => _runCommand(() async {
                  final controller = widget.scaleController;
                  if (controller == null) {
                    await widget.scale.wakeDisplay();
                  } else {
                    await controller.wakeDisplayOnScale(widget.scale);
                  }
                }),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ShadButton.outline(
                child: Text(context.l10n.sleep),
                onPressed: () => _runCommand(() async {
                  final controller = widget.scaleController;
                  if (controller == null) {
                    await widget.scale.sleepDisplay();
                  } else {
                    await controller.sleepDisplayOnScale(widget.scale);
                  }
                }),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        Text(context.l10n.timer, style: theme.textTheme.small),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: ShadButton.outline(
                size: ShadButtonSize.sm,
                child: Text(context.l10n.start),
                onPressed: () => _runCommand(() async {
                  final controller = widget.scaleController;
                  if (controller == null) {
                    await widget.scale.startTimer();
                  } else {
                    await controller.startTimerOnScale(widget.scale);
                  }
                }),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: ShadButton.outline(
                size: ShadButtonSize.sm,
                child: Text(context.l10n.stop),
                onPressed: () => _runCommand(() async {
                  final controller = widget.scaleController;
                  if (controller == null) {
                    await widget.scale.stopTimer();
                  } else {
                    await controller.stopTimerOnScale(widget.scale);
                  }
                }),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: ShadButton.outline(
                size: ShadButtonSize.sm,
                child: Text(context.l10n.reset),
                onPressed: () => _runCommand(() async {
                  final controller = widget.scaleController;
                  if (controller == null) {
                    await widget.scale.resetTimer();
                  } else {
                    await controller.resetTimerOnScale(widget.scale);
                  }
                }),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
