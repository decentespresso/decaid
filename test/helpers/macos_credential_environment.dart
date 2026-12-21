import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

Future<Directory> setUpMacOSCredentialEnvironment() async {
  final directory = await Directory.systemTemp.createTemp('macos-credentials-');
  final previousPaths = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _SupportDirectory(directory.path);
  const channel = MethodChannel('dev.fluttercommunity.plus/device_info');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    expect(call.method, 'getDeviceInfo');
    return {
      'computerName': 'test',
      'hostName': 'test',
      'arch': 'arm64',
      'model': 'test',
      'modelName': 'test',
      'kernelVersion': 'test',
      'osRelease': 'test',
      'majorVersion': 15,
      'minorVersion': 0,
      'patchVersion': 0,
      'activeCPUs': 1,
      'memorySize': 1024,
      'cpuFrequency': 1,
      'systemGUID': 'test-machine-a',
    };
  });
  addTearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    PathProviderPlatform.instance = previousPaths;
    await directory.delete(recursive: true);
  });
  return directory;
}

class _SupportDirectory extends PathProviderPlatform {
  _SupportDirectory(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}
