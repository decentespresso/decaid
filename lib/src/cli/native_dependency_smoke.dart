import 'dart:io';

import 'package:reaprime/src/services/serial/native_serial_smoke.dart';
import 'package:reaprime/src/services/storage/native_plugin_admission.dart';
import 'package:reaprime/src/services/storage/new_owner_recovery_owner.dart';
import 'package:reaprime/src/services/storage/new_owner_recovery_startup.dart';

const String nativeDependencyCheckPassedPrefix =
    'Native dependency check passed';

const String nativeDependencyCheckFailedPrefix =
    'Native dependency check failed';

const int nativeDependencyCheckFailureExitCode = 1;

const String nativeSerialOverrideEnvironmentVariable = 'LIBSERIALPORT_PATH';

const bool _overrideDefinedInBuild = bool.hasEnvironment(
  nativeSerialOverrideEnvironmentVariable,
);
const bool _simulateDefinedInBuild = bool.hasEnvironment('simulate');

String? nativeDependencyCheckRejection({
  required bool overrideDefinedInBuild,
  required bool simulateDefinedInBuild,
  required String? overrideEnvironmentValue,
}) {
  if (overrideDefinedInBuild) {
    return '$nativeSerialOverrideEnvironmentVariable is set at compile time, '
        'so the check would not report on the dependency this build ships';
  }
  if ((overrideEnvironmentValue ?? '').isNotEmpty) {
    return '$nativeSerialOverrideEnvironmentVariable is set in the launch '
        'environment, so the check would not report on the dependency this '
        'build ships';
  }
  if (simulateDefinedInBuild) {
    return 'simulate is set at compile time, so this is a simulated build '
        'rather than the one the check verifies';
  }
  return null;
}

Future<int> runNativeDependencyCheck({
  required Map<String, String> environment,
  required Future<NewOwnerRecoveryStartup> Function() openRecoveryStartup,
  Future<void> Function()? admitPlugins,
  Future<List<String>> Function()? listAvailablePorts,
  Future<void> Function()? confirmRawListStatus,
  void Function(String line)? writeLine,
  void Function(String line)? writeError,
}) async {
  final writeOut = writeLine ?? stdout.writeln;
  final writeErr = writeError ?? stderr.writeln;

  int fail(String detail) {
    writeOut('$nativeDependencyCheckFailedPrefix: $detail');
    return nativeDependencyCheckFailureExitCode;
  }

  final rejection = nativeDependencyCheckRejection(
    overrideDefinedInBuild: _overrideDefinedInBuild,
    simulateDefinedInBuild: _simulateDefinedInBuild,
    overrideEnvironmentValue:
        environment[nativeSerialOverrideEnvironmentVariable],
  );
  if (rejection != null) return fail(rejection);

  final inventory = NativeSerialInventory();
  final admit = admitPlugins ?? admitNativePlugins;
  final listPorts = listAvailablePorts ?? inventory.availablePorts;
  final confirmRaw =
      confirmRawListStatus ?? () async => inventory.confirmRawListStatus();

  NewOwnerRecoveryStartup? opened;
  String? failure;
  var portCount = 0;
  try {
    await runNewOwnerRecoveryStartup(
      open: () async {
        final startup = await openRecoveryStartup();
        opened = startup;
        return startup;
      },
      openNormalDiagnostics: () async {},
      startNormalServices: () async {
        final outcome = await _checkNativeSerial(
          admit: admit,
          listPorts: listPorts,
          confirmRawListStatus: confirmRaw,
        );
        portCount = outcome.portCount;
        failure = outcome.failure;
      },
      writeRecoveryDiagnostics: (message) async {
        writeErr(message);
        return null;
      },
      presentRecovery: (admission, logFilePath) {
        failure =
            'new-owner recovery state "${admission.kind.name}" blocks '
            'startup: ${admission.detail}';
      },
      presentFailure: (error, stackTrace, logFilePath) {
        failure = 'new-owner recovery startup failed: $error';
      },
    );
  } finally {
    try {
      opened?.release();
    } catch (error) {
      final releaseFailure =
          'releasing new-owner recovery ownership failed: $error';
      failure = failure == null ? releaseFailure : '$failure; $releaseFailure';
    }
  }

  final failed = failure;
  if (failed != null) return fail(failed);
  writeOut(
    '$nativeDependencyCheckPassedPrefix: $portCount serial port(s) enumerated',
  );
  return 0;
}

typedef _CheckOutcome = ({int portCount, String? failure});

Future<_CheckOutcome> _checkNativeSerial({
  required Future<void> Function() admit,
  required Future<List<String>> Function() listPorts,
  required Future<void> Function() confirmRawListStatus,
}) async {
  try {
    await admit();
  } catch (error) {
    return (portCount: 0, failure: 'native plugin admission failed: $error');
  }

  final List<String> ports;
  try {
    ports = await listPorts();
  } catch (error) {
    return (portCount: 0, failure: 'serial enumeration failed: $error');
  }

  if (ports.isEmpty) {
    try {
      await confirmRawListStatus();
    } catch (error) {
      return (
        portCount: 0,
        failure:
            'serial enumeration reported no ports and the native status did '
            'not confirm an empty inventory: $error',
      );
    }
  }

  return (portCount: ports.length, failure: null);
}
