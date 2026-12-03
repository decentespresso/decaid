import 'dart:io';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/apk_validation_result.dart';

class InvalidApkException implements Exception {
  const InvalidApkException();
}

class ApkInstaller {
  ApkInstaller({bool? platformIsAndroid})
    : _isAndroid = platformIsAndroid ?? Platform.isAndroid;

  final bool _isAndroid;
  static const MethodChannel _channel = MethodChannel(
    'com.reaprime.updater/apk_installer',
  );
  final Logger _log = Logger('ApkInstaller');

  Future<bool> isValidApk(String path) async {
    try {
      final file = await File(path).stat();
      if (file.type != FileSystemEntityType.file) {
        _log.warning(
          'APK validation rejected: file is missing or not a regular file',
        );
        return false;
      }
      if (file.size == 0) {
        _log.warning('APK validation rejected: file is empty');
        return false;
      }
      if (!_isAndroid) {
        _log.warning(
          'APK validation rejected: Android platform is unavailable',
        );
        return false;
      }
      final response = await _channel.invokeMethod<Object?>('isValidApk', {
        'apkPath': path,
      });
      final validation = ApkValidationResult.decode(response);
      if (validation == null) {
        _log.warning(
          'APK validation rejected: native validation response was invalid',
        );
        return false;
      }
      if (!validation.valid) {
        _log.warning('APK validation rejected: ${validation.reason}');
      }
      return validation.valid;
    } on FileSystemException catch (error) {
      _log.warning(
        'APK validation rejected: file inspection failed (${error.runtimeType})',
      );
      return false;
    } on Object {
      _log.warning('APK validation rejected: native validation failed');
      return false;
    }
  }

  Future<bool> installApk(String apkPath) async {
    if (!_isAndroid) {
      throw UnsupportedError('APK installation is only supported on Android');
    }

    try {
      _log.info('Installing APK from $apkPath');

      final bool? result = await _channel.invokeMethod('installApk', {
        'apkPath': apkPath,
      });

      return result ?? false;
    } on PlatformException catch (e, stackTrace) {
      if (e.code == 'INVALID_APK') {
        final validation = ApkValidationResult.decode(e.details);
        _log.warning(
          validation == null || validation.valid
              ? 'APK validation rejected: native validation response was invalid'
              : 'APK validation rejected: ${validation.reason}',
        );
        throw const InvalidApkException();
      }
      _log.severe('Failed to install APK: ${e.message}', e, stackTrace);
      rethrow;
    }
  }

  Future<bool> canInstallPackages() async {
    if (!_isAndroid) {
      return false;
    }

    try {
      final bool? result = await _channel.invokeMethod('canInstallPackages');
      return result ?? false;
    } on PlatformException catch (e) {
      _log.warning('Failed to check install permission: ${e.message}');
      return false;
    }
  }

  Future<void> requestInstallPermission() async {
    if (!_isAndroid) {
      return;
    }

    try {
      await _channel.invokeMethod('requestInstallPermission');
    } on PlatformException catch (e) {
      _log.warning('Failed to request install permission: ${e.message}');
      rethrow;
    }
  }
}
