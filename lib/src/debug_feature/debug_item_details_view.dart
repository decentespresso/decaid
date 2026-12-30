import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/debug_feature/calibration_debug_card.dart';
import 'package:reaprime/src/debug_feature/firmware_managed_install.dart';
import 'package:reaprime/src/debug_feature/firmware_upload_progress.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/de1_rawmessage.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

String debugViewTitle(De1Interface machine) =>
    machine is BengleInterface ? 'Bengle Details' : 'DE1 Details';

class De1DebugView extends StatefulWidget {
  const De1DebugView({
    super.key,
    required this.machine,
    required this.de1Controller,
    this.managedInstall,
    this.managedBetaInstall,
  });

  static const routeName = '/debug_details';

  final De1Interface machine;
  final De1Controller? de1Controller;
  final FirmwareManagedInstallBinding? managedInstall;
  final FirmwareManagedInstallBinding? managedBetaInstall;

  @override
  State<De1DebugView> createState() => _De1DebugViewState();
}

class _De1DebugViewState extends State<De1DebugView> {
  var _lastDate = DateTime.now();
  late final Future<void> _connection;

  De1Controller? get _machineController =>
      identical(widget.de1Controller?.connectedDe1OrNull, widget.machine)
      ? widget.de1Controller
      : null;

  @override
  void initState() {
    super.initState();
    _connection =
        _machineController != null &&
            (identical(widget.managedInstall?.machine, widget.machine) ||
                identical(widget.managedBetaInstall?.machine, widget.machine))
        ? Future<void>.value()
        : widget.machine.onConnect();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.message(debugViewTitle(widget.machine))),
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [_buildStateDropdown(context)],
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth > 900;
            if (isWide) {
              return _buildWideLayout(theme);
            }
            return _buildNarrowLayout(theme);
          },
        ),
      ),
    );
  }

  Widget _buildStateDropdown(BuildContext context) {
    return ShadSelect<MachineState>(
      placeholder: Text(context.l10n.setState),
      initialValue: null,
      selectedOptionBuilder: (context, state) => Text(state.name),
      onChanged: (state) {
        if (state != null) {
          final controller = _machineController;
          if (controller == null) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(context.l10n.machineControllerUnavailable),
              ),
            );
            return;
          }
          controller.requestMachineState(state);
        }
      },
      options: MachineState.values
          .where((s) => s != MachineState.pistonPurge)
          .map((s) => ShadOption<MachineState>(value: s, child: Text(s.name)))
          .toList(),
    );
  }

  Widget _buildWideLayout(ShadThemeData theme) {
    return SingleChildScrollView(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _buildShotSnapshotCard(theme)),
                  const SizedBox(width: 12),
                  Expanded(child: _buildShotSettingsCard(theme)),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _buildWaterLevelsCard(theme)),
                  const SizedBox(width: 12),
                  Expanded(child: _buildMachineInfoCard(theme)),
                ],
              ),
              const SizedBox(height: 12),
              _buildCalibrationCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNarrowLayout(ShadThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _buildShotSnapshotCard(theme),
        const SizedBox(height: 12),
        _buildShotSettingsCard(theme),
        const SizedBox(height: 12),
        _buildWaterLevelsCard(theme),
        const SizedBox(height: 12),
        _buildMachineInfoCard(theme),
        const SizedBox(height: 12),
        _buildCalibrationCard(),
      ],
    );
  }

  Widget _buildCalibrationCard() {
    return FutureBuilder<void>(
      future: _connection,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return ShadCard(
            title: Text(context.l10n.calibration),
            child: const Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        if (snapshot.hasError) {
          return ShadCard(
            title: Text(context.l10n.calibration),
            child: Text(context.l10n.machineConnectionFailed),
          );
        }
        return CalibrationDebugCard(
          machine: widget.machine,
          writeCalibration: _writeCalibration,
        );
      },
    );
  }

  Widget _buildShotSnapshotCard(ShadThemeData theme) {
    return ShadCard(
      title: Text(context.l10n.shotSnapshot),
      child: StreamBuilder<MachineSnapshot>(
        stream: widget.machine.currentSnapshot,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.active) {
            final diff =
                snapshot.data?.timestamp.difference(_lastDate) ?? Duration.zero;
            _lastDate = snapshot.data?.timestamp ?? DateTime.now();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: _buildMachineStateRows(snapshot, diff),
            );
          } else if (snapshot.connectionState == ConnectionState.waiting) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(context.l10n.connecting2, style: theme.textTheme.muted),
              ],
            );
          }
          return Text(
            context.l10n.waitingForData,
            style: theme.textTheme.muted,
          );
        },
      ),
    );
  }

  List<Widget> _buildMachineStateRows(
    AsyncSnapshot<MachineSnapshot> snapshot,
    Duration diff,
  ) {
    final data = snapshot.data;
    return [
      _dataRow(
        context.l10n.state,
        '${data?.state.state} · ${data?.state.substate}',
      ),
      _dataRow(
        context.l10n.steamTemp,
        '${data?.steamTemperature.toStringAsFixed(2)}°',
      ),
      _dataRow(
        context.l10n.groupTemp,
        '${data?.groupTemperature.toStringAsFixed(2)}°',
      ),
      _dataRow(context.l10n.flow, data?.flow.toStringAsFixed(2) ?? '—'),
      _dataRow(context.l10n.pressure, data?.pressure.toStringAsFixed(2) ?? '—'),
      _dataRow(
        context.l10n.targetMix,
        '${data?.targetMixTemperature.toStringAsFixed(2)}°',
      ),
      _dataRow(
        context.l10n.targetHead,
        '${data?.targetGroupTemperature.toStringAsFixed(2)}°',
      ),
      _dataRow(
        context.l10n.targetPress,
        data?.targetPressure.toStringAsFixed(2) ?? '—',
      ),
      _dataRow(context.l10n.targetFlow, data?.flow.toStringAsFixed(2) ?? '—'),
      _dataRow(context.l10n.updateFreq, '${diff.inMilliseconds}ms'),
    ];
  }

  Widget _dataRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(label, style: ShadTheme.of(context).textTheme.muted),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  Widget _buildShotSettingsCard(ShadThemeData theme) {
    return ShadCard(
      title: Text(context.l10n.shotSettings),
      child: StreamBuilder<De1ShotSettings>(
        stream: widget.machine.shotSettings,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.active) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _dataRow(
                  context.l10n.steamSetting,
                  '0x${snapshot.data!.steamSetting.toRadixString(16).padLeft(2, '0')}',
                ),
                _dataRow(
                  context.l10n.targetGroup,
                  '${snapshot.data!.groupTemp.toStringAsFixed(1)}°',
                ),
              ],
            );
          }
          return Text(
            context.l10n.waitingForData,
            style: theme.textTheme.muted,
          );
        },
      ),
    );
  }

  Widget _buildWaterLevelsCard(ShadThemeData theme) {
    return ShadCard(
      title: Text(context.l10n.waterLevels),
      child: StreamBuilder<De1WaterLevels>(
        stream: widget.machine.waterLevels,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.active) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _dataRow(
                  context.l10n.waterLevel,
                  '${snapshot.data!.currentLevel}',
                ),
                _dataRow(
                  context.l10n.threshold,
                  '${snapshot.data!.refillLevel}',
                ),
              ],
            );
          }
          return Text(
            context.l10n.waitingForData,
            style: theme.textTheme.muted,
          );
        },
      ),
    );
  }

  Widget _buildMachineInfoCard(ShadThemeData theme) {
    final managedInstall = managedInstallClientFor(
      widget.managedInstall,
      widget.machine,
    );
    final betaInstall = managedInstallClientFor(
      widget.managedBetaInstall,
      widget.machine,
    );
    return ShadCard(
      title: Text(context.l10n.machineInfo),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(context.l10n.firmware(widget.machine.machineInfo.version)),
          ShadButton.outline(
            size: ShadButtonSize.sm,
            child: Text(context.l10n.updateFromFile),
            onPressed: () => _startFirmwareUpdate(),
          ),
          if (managedInstall != null) ...[
            const SizedBox(height: 8),
            ShadButton.outline(
              key: managedFirmwareEntryKey,
              size: ShadButtonSize.sm,
              child: Text(context.l10n.checkStableFirmware),
              onPressed: () => _openManagedInstall(managedInstall),
            ),
          ],
          if (betaInstall != null) ...[
            const SizedBox(height: 8),
            ShadButton.outline(
              size: ShadButtonSize.sm,
              child: Text(context.l10n.checkBetaFirmware),
              onPressed: () => _openManagedInstall(betaInstall, isBeta: true),
            ),
          ],
          const SizedBox(height: 16),
          _serialComms(),
        ],
      ),
    );
  }

  Future<void> _openManagedInstall(
    FirmwareManagedInstallClient client, {
    bool isBeta = false,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) =>
          FirmwareManagedInstallDialog(client: client, isBeta: isBeta),
    );
  }

  Future<void> _startFirmwareUpdate() async {
    final result = await FilePicker.pickFiles();
    if (result == null) return;

    final file = File(result.files.single.path!);
    final data = await file.readAsBytes();
    if (!mounted) return;

    final progress = FirmwareUploadProgress();
    var cancelled = false;

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) {
        return PopScope(
          canPop: true,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) {
              cancelled = true;
              final controller = _machineController;
              if (controller == null) {
                widget.machine.cancelFirmwareUpload();
              } else {
                controller.cancelFirmwareUpload();
              }
            }
          },
          child: ShadDialog(
            title: Text(dialogContext.l10n.updatingFirmware),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: FirmwareUploadProgressView(progress: progress),
            ),
          ),
        );
      },
    );

    try {
      final controller = _machineController;
      if (controller == null) {
        await widget.machine.updateFirmware(data, onProgress: progress.report);
      } else {
        await controller.updateFirmware(data, onProgress: progress.report);
      }
    } on FirmwareUpdateInProgressException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.aFirmwareUpdateIsAlreadyInProgress),
          ),
        );
      }
      return;
    } catch (e) {
      if (cancelled) return;
      if (mounted) {
        Navigator.of(context).pop();
        showShadDialog(
          context: context,
          builder: (context) => ShadDialog(
            title: Text(context.l10n.firmwareUpdateFailed),
            actions: [
              ShadButton(
                child: Text(context.l10n.ok),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
            child: Text(e.toString()),
          ),
        );
      }
      return;
    }

    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _writeCalibration(De1Calibration calibration) {
    final controller = _machineController;
    if (controller == null) return widget.machine.writeCalibration(calibration);
    return controller.runDeviceWrite(
      (machine) => machine.writeCalibration(calibration),
    );
  }

  final TextEditingController _serialPayloadController =
      TextEditingController();
  final TextEditingController _serialCharacteristicController =
      TextEditingController();

  Widget _serialComms() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 8.0,
      children: [
        Text(context.l10n.sendRawCommand),
        Text(context.l10n.characteristicForBle),
        ShadInput(
          controller: _serialCharacteristicController,
          placeholder: Text(context.l10n.eG0000ff01),
        ),
        Text(context.l10n.payload),
        ShadInput(
          controller: _serialPayloadController,
          placeholder: Text(context.l10n.hexOrAscii),
        ),
        ShadButton(
          size: ShadButtonSize.sm,
          child: Text(context.l10n.send),
          onPressed: () {
            final message = De1RawMessage(
              type: De1RawMessageType.request,
              operation: De1RawOperationType.write,
              characteristicUUID: _serialCharacteristicController.text,
              payload: _serialPayloadController.text,
            );
            final controller = _machineController;
            if (controller == null) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(context.l10n.machineControllerUnavailable),
                ),
              );
              return;
            }
            controller.sendRawMessage(message);
          },
        ),
      ],
    );
  }

  @override
  void dispose() {
    _serialPayloadController.dispose();
    _serialCharacteristicController.dispose();
    super.dispose();
  }
}
