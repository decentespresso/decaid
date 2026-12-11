import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/apk_installer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.reaprime.updater/apk_installer');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late ApkInstaller installer;

  setUp(() => installer = ApkInstaller(platformIsAndroid: true));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('permission request waits for the native activity result', () async {
    final returned = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (_) => returned.future);
    var completed = false;
    final pending = installer.requestInstallPermission().then((_) {
      completed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);

    returned.complete();
    await pending;
    expect(completed, isTrue);
  });

  test(
    'missing, empty and non-file APK paths never reach the native bridge',
    () async {
      final directory = await Directory.systemTemp.createTemp('apk-preflight-');
      addTearDown(() => directory.delete(recursive: true));
      final empty = File('${directory.path}/empty.apk');
      await empty.writeAsBytes([]);
      var nativeCalls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        nativeCalls++;
        return true;
      });

      for (final path in [
        directory.path,
        empty.path,
        '${directory.path}/missing.apk',
      ]) {
        expect(await installer.isValidApk(path), isFalse);
      }
      expect(nativeCalls, 0);
    },
  );

  test('preflight rejections record an actionable diagnostic reason', () async {
    final directory = await Directory.systemTemp.createTemp('apk-diagnostics-');
    addTearDown(() => directory.delete(recursive: true));
    final empty = File('${directory.path}/empty.apk');
    await empty.writeAsBytes([]);
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    addTearDown(() => Logger.root.level = previousLevel);

    expect(
      await installer.isValidApk('${directory.path}/missing.apk'),
      isFalse,
    );
    expect(await installer.isValidApk(empty.path), isFalse);
    expect(
      records.map((record) => record.message),
      containsAll(<String>[
        'APK validation rejected: file is missing or not a regular file',
        'APK validation rejected: file is empty',
      ]),
    );
  });

  test(
    'native invalid APK failures use the shared validation exception',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'INVALID_APK', message: 'APK is invalid');
      });

      await expectLater(
        installer.installApk('/cached.apk'),
        throwsA(isA<InvalidApkException>()),
      );
    },
  );

  test('native rejection reasons reach the application logger', () async {
    final directory = await Directory.systemTemp.createTemp('apk-native-');
    addTearDown(() => directory.delete(recursive: true));
    final apk = File('${directory.path}/candidate.apk')
      ..writeAsBytesSync(const [1]);
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    addTearDown(() => Logger.root.level = previousLevel);

    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'isValidApk');
      return <String, Object?>{
        'valid': false,
        'code': 'missing_signing_metadata',
        'reason': 'APK does not contain signing certificate metadata',
      };
    });

    expect(await installer.isValidApk(apk.path), isFalse);
    expect(
      records.map((record) => record.message),
      contains(
        'APK validation rejected: APK does not contain signing certificate metadata',
      ),
    );
  });

  test('malformed native validation responses fail closed', () async {
    final directory = await Directory.systemTemp.createTemp('apk-native-');
    addTearDown(() => directory.delete(recursive: true));
    final apk = File('${directory.path}/candidate.apk')
      ..writeAsBytesSync(const [1]);
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return <String, Object?>{
        'valid': true,
        'code': 'valid',
        'reason': 'injected',
      };
    });

    expect(await installer.isValidApk(apk.path), isFalse);
    expect(calls, 1);
  });

  test('unexpected native validation exceptions are logged safely', () async {
    final directory = await Directory.systemTemp.createTemp('apk-native-');
    addTearDown(() => directory.delete(recursive: true));
    final apk = File('${directory.path}/candidate.apk')
      ..writeAsBytesSync(const [1]);
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    addTearDown(() => Logger.root.level = previousLevel);
    messenger.setMockMethodCallHandler(
      channel,
      (_) => throw PlatformException(
        code: 'NATIVE_FAILURE',
        message: 'private path and payload',
      ),
    );

    expect(await installer.isValidApk(apk.path), isFalse);
    final record = records.singleWhere(
      (record) => record.message.startsWith('APK validation rejected:'),
    );
    expect(record.message, 'APK validation rejected: native validation failed');
    expect(record.error, isNull);
    expect(record.stackTrace, isNull);
    expect(record.message, isNot(contains('private')));
  });

  test('FileSystemException diagnostics omit error, stack and path', () async {
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    addTearDown(() => Logger.root.level = previousLevel);

    await IOOverrides.runZoned(
      () async =>
          expect(await installer.isValidApk('/private/candidate.apk'), isFalse),
      stat: (_) async => throw const FileSystemException(
        'private filesystem payload',
        '/private/candidate.apk',
      ),
    );

    final record = records.singleWhere(
      (record) => record.message.startsWith('APK validation rejected:'),
    );
    expect(
      record.message,
      'APK validation rejected: file inspection failed (FileSystemException)',
    );
    expect(record.error, isNull);
    expect(record.stackTrace, isNull);
    expect(record.message, isNot(contains('private')));
    expect(record.message, isNot(contains('/private')));
  });

  test(
    'final invalid APK success-shaped or malformed details fail safely',
    () async {
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      addTearDown(() => Logger.root.level = previousLevel);
      final details = <Object?>[
        <String, Object?>{'valid': true, 'code': 'valid', 'reason': null},
        <String, Object?>{
          'valid': false,
          'code': 'injected',
          'reason': 'raw native payload /private/cert',
        },
        null,
      ];
      for (final detail in details) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(
            code: 'INVALID_APK',
            message: 'raw native message /private/cert',
            details: detail,
          ),
        );
        await expectLater(
          installer.installApk('/cached.apk'),
          throwsA(isA<InvalidApkException>()),
        );
        final record = records.lastWhere(
          (record) => record.message.startsWith('APK validation rejected:'),
        );
        expect(
          record.message,
          'APK validation rejected: native validation response was invalid',
        );
        expect(record.message, isNot(contains('private')));
        expect(record.error, isNull);
        expect(record.stackTrace, isNull);
      }
    },
  );

  test('other native installation failures remain genuine errors', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'INSTALL_FAILED');
    });

    await expectLater(
      installer.installApk('/cached.apk'),
      throwsA(isA<PlatformException>()),
    );
  });
}
