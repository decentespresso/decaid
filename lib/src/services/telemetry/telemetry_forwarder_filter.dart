import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/telemetry/anonymization.dart';
import 'package:reaprime/src/services/telemetry/crashlytics_error_filter.dart';
import 'package:reaprime/src/services/telemetry/error_report_throttle.dart';
import 'package:reaprime/src/services/telemetry/log_buffer.dart';
import 'package:reaprime/src/services/telemetry/telemetry_service.dart';
import 'package:reaprime/src/util/remote_error.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';

const _webUiStorageLoggerName = 'WebUIStorage';
const _skinAlreadyExistsPrefix = 'Skin already exists';
const _benignNetworkErrorPrefixes = [
  'Exception: Failed to fetch GitHub release:',
  'Exception: Failed to download:',
];

const _httpFetcherLoggers = <String>{_webUiStorageLoggerName, 'AndroidUpdater'};

void forwardLogRecordToTelemetry(
  LogRecord record, {
  required LogBuffer logBuffer,
  required ErrorReportThrottle throttle,
  required TelemetryService telemetry,
}) {
  if (record.level < Level.WARNING) return;
  final scrubbed = Anonymization.scrubString(
    '${record.level.name}: ${record.loggerName}: ${record.message}',
  );
  logBuffer.append(scrubbed);
  if (!shouldForwardToTelemetry(record)) return;
  if (!throttle.shouldReport(scrubbed)) return;
  telemetry.recordError(
    record.error ?? scrubbed,
    record.stackTrace,
    fatal: false,
  );
}

bool shouldForwardToTelemetry(LogRecord record) {
  if (record.level < Level.SEVERE) return false;

  if (record.loggerName == 'StatusPublisher' && record.error == null) {
    return false;
  }
  if (record.loggerName == 'DataManagement' &&
      record.error is UserFacingFormatException) {
    return false;
  }

  if (record.error is DeviceNotConnectedException) return false;
  if (record.error is MmrTimeoutException) return false;
  if (record.error case final error? when isBenignFrameworkError(error)) {
    return false;
  }

  if (record.loggerName == _webUiStorageLoggerName &&
      record.message.startsWith(_skinAlreadyExistsPrefix)) {
    return false;
  }

  if (_httpFetcherLoggers.contains(record.loggerName) &&
      _isTransientNetworkError(record.error)) {
    return false;
  }

  return true;
}

bool _isTransientNetworkError(Object? error) {
  if (error == null) return false;
  if (error is RemoteServiceException) return true;
  if (error is SocketException) return true;
  if (error is TimeoutException) return true;
  if (error is HttpException) return true;
  if (error.runtimeType.toString() == 'ClientException') return true;
  final asString = error.toString();
  for (final prefix in _benignNetworkErrorPrefixes) {
    if (asString.startsWith(prefix)) return true;
  }
  return false;
}
