import 'dart:async';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_scaffold.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:universal_ble/universal_ble.dart';

import '../onboarding_controller.dart';

final _log = Logger('PermissionsStep');

OnboardingStep createPermissionsStep() {
  return OnboardingStep(
    id: 'permissions',
    shouldShow: () => _checkPermissionsNeeded(),
    builder: (controller) =>
        _PermissionsStepView(onboardingController: controller),
  );
}

Future<bool> _checkPermissionsNeeded() async {
  if (Platform.isAndroid) {
    final info = await DeviceInfoPlugin().androidInfo;
    if (info.version.sdkInt >= 31) {
      final scan = await Permission.bluetoothScan.status;
      final connect = await Permission.bluetoothConnect.status;
      return !scan.isGranted || !connect.isGranted;
    } else {
      final bt = await Permission.bluetooth.status;
      final loc = await Permission.locationWhenInUse.status;
      return !bt.isGranted || !loc.isGranted;
    }
  } else if (Platform.isIOS) {
    final bt = await Permission.bluetooth.status;
    return !bt.isGranted;
  }
  return false;
}

class _PermissionsStepView extends StatefulWidget {
  final OnboardingController onboardingController;
  const _PermissionsStepView({required this.onboardingController});

  @override
  State<_PermissionsStepView> createState() => _PermissionsStepViewState();
}

class _PermissionsStepViewState extends State<_PermissionsStepView> {
  late final Future<void> _permissionsFuture;
  late final StepVisit _visit;

  @override
  void initState() {
    super.initState();
    _visit = widget.onboardingController.currentVisit;
    _permissionsFuture = Future<void>(_requestPermissions);
  }

  Future<void> _requestPermissions() async {
    final controller = widget.onboardingController;
    if (!controller.beginStepAction(_visit)) return;
    try {
      if (Platform.isAndroid) {
        final sdkVersion = await _getAndroidSdkVersion();
        if (!controller.isCurrentVisit(_visit)) return;
        if (sdkVersion >= 31) {
          await Permission.bluetoothScan.request();
          if (!controller.isCurrentVisit(_visit)) return;
          await Permission.bluetoothConnect.request();
          if (!controller.isCurrentVisit(_visit)) return;
        } else {
          await Permission.bluetooth.request();
          if (!controller.isCurrentVisit(_visit)) return;
          await Permission.locationWhenInUse.request();
          if (!controller.isCurrentVisit(_visit)) return;
        }

        await Permission.notification.request();
        if (!controller.isCurrentVisit(_visit)) return;

        final batteryOptStatus =
            await Permission.ignoreBatteryOptimizations.status;
        if (!batteryOptStatus.isGranted) {
          await Permission.ignoreBatteryOptimizations.request();
          if (!controller.isCurrentVisit(_visit)) return;
        }
      } else if (Platform.isIOS) {
        await Permission.bluetooth.request();
        if (!controller.isCurrentVisit(_visit)) return;
      } else {
        try {
          await UniversalBle.availabilityStream
              .firstWhere((e) => e == AvailabilityState.poweredOn)
              .timeout(Duration(seconds: 5));
        } on TimeoutException {
          _log.warning(
            'Bluetooth availability check timed out, continuing without BLE',
          );
        }
        if (!controller.isCurrentVisit(_visit)) return;
      }

      if (!mounted) return;
      await controller.advance(visit: _visit);
    } finally {
      controller.endStepAction(_visit);
    }
  }

  Future<int> _getAndroidSdkVersion() async {
    final androidInfo = await DeviceInfoPlugin().androidInfo;
    return androidInfo.version.sdkInt;
  }

  @override
  Widget build(BuildContext context) {
    return OnboardingScaffold(
      semanticsLabel: context.l10n.requestingPermissions,
      body: [
        FutureBuilder<void>(
          future: _permissionsFuture,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Semantics(
                liveRegion: true,
                child: Text(context.l10n.error(snapshot.error!)),
              );
            }
            return Column(
              spacing: 16,
              children: [
                SizedBox(
                  width: 200,
                  child: Semantics(
                    label: context.l10n.requestingPermissions,
                    child: ShadProgress(),
                  ),
                ),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    context.l10n.requestingPermissions2,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}
