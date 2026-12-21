import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:logging_appenders/logging_appenders.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:reaprime/src/models/feedback/feedback_request.dart';
import 'package:reaprime/src/services/apk_installer.dart';
import 'package:reaprime/src/services/feedback_service.dart';

class _FakePathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePathProvider(this.directory);

  final Directory directory;

  @override
  Future<String?> getApplicationDocumentsPath() async => directory.path;

  @override
  Future<String?> getApplicationSupportPath() async => directory.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.reaprime.updater/apk_installer');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late ApkInstaller installer;
  late File apk;

  setUp(() async {
    installer = ApkInstaller(platformIsAndroid: true);
    final directory = await Directory.systemTemp.createTemp('apk-contract-');
    addTearDown(() => directory.delete(recursive: true));
    apk = File('${directory.path}/candidate.apk')..writeAsBytesSync(const [1]);
  });

  tearDown(() => messenger.setMockMessageHandler(channel.name, null));

  test(
    'shared native envelopes decode through the product Dart channel',
    () async {
      final fixture = jsonDecode(
        File('test/fixtures/apk_validation_bridge.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final requests = fixture['requests'] as Map<String, dynamic>;
      final canonicalPath = requests['canonicalApkPath'] as String;
      final cases = fixture['cases'] as List<dynamic>;
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      addTearDown(() => Logger.root.level = previousLevel);

      final stat = apk.statSync();
      await IOOverrides.runZoned(() async {
        for (final entry in cases.cast<Map<String, dynamic>>()) {
          final bytes = base64Decode(entry['encodedEnvelopeBase64'] as String);
          messenger.setMockMessageHandler(
            channel.name,
            (_) async => ByteData.sublistView(Uint8List.fromList(bytes)),
          );

          final valid = await installer.isValidApk(canonicalPath);
          final response = entry['response'] as Map<String, dynamic>;
          expect(valid, response['valid']);
          if (response['valid'] == false) {
            expect(
              records.last.message,
              'APK validation rejected: ${response['reason']}',
            );
          }
        }
      }, stat: (_) async => stat);
    },
  );

  test('product channel serializes shared request envelopes', () async {
    final fixture = jsonDecode(
      File('test/fixtures/apk_validation_bridge.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final requests = fixture['requests'] as Map<String, dynamic>;
    final canonicalPath = requests['canonicalApkPath'] as String;
    final expectedRequests = <String>[
      requests['isValidApkEnvelopeBase64'] as String,
      requests['installApkEnvelopeBase64'] as String,
    ];
    final initialResponse = const StandardMethodCodec().encodeSuccessEnvelope(
      <String, Object?>{'valid': true, 'code': 'valid', 'reason': null},
    );
    final installResponse = const StandardMethodCodec().encodeSuccessEnvelope(
      true,
    );
    var call = 0;
    messenger.setMockMessageHandler(channel.name, (message) async {
      expect(message, isNotNull);
      expect(
        _byteDataBytes(message!),
        orderedEquals(base64Decode(expectedRequests[call++])),
      );
      return call == 1 ? initialResponse : installResponse;
    });

    final stat = apk.statSync();
    await IOOverrides.runZoned(() async {
      expect(await installer.isValidApk(canonicalPath), isTrue);
      expect(await installer.installApk(canonicalPath), isTrue);
    }, stat: (_) async => stat);
    expect(call, 2);
  });

  test(
    'null, malformed, missing and absent native responses fail closed',
    () async {
      final codec = const StandardMethodCodec();
      final responses = <ByteData?>[
        codec.encodeSuccessEnvelope(null),
        codec.encodeSuccessEnvelope(<String, Object?>{
          'valid': true,
          'code': 'valid',
          'reason': 'unexpected',
        }),
        codec.encodeSuccessEnvelope(<String, Object?>{'valid': true}),
      ];
      for (final response in responses) {
        messenger.setMockMessageHandler(channel.name, (_) async => response);
        expect(await installer.isValidApk(apk.path), isFalse);
      }

      messenger.setMockMessageHandler(channel.name, null);
      expect(await installer.isValidApk(apk.path), isFalse);
    },
  );

  test(
    'native-certified final rejection envelope reaches the product installer',
    () async {
      final entry = _fixtureCases.singleWhere(
        (entry) => entry['name'] == 'signer_mismatch',
      );
      final bytes = base64Decode(entry['installErrorEnvelopeBase64'] as String);
      final fixture = jsonDecode(
        File('test/fixtures/apk_validation_bridge.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final requests = fixture['requests'] as Map<String, dynamic>;
      var calls = 0;
      messenger.setMockMessageHandler(channel.name, (message) async {
        expect(message, isNotNull);
        expect(
          _byteDataBytes(message!),
          orderedEquals(
            base64Decode(requests['installApkEnvelopeBase64'] as String),
          ),
        );
        calls++;
        return ByteData.sublistView(Uint8List.fromList(bytes));
      });
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      addTearDown(() => Logger.root.level = previousLevel);

      await expectLater(
        installer.installApk('/fixture.apk'),
        throwsA(isA<InvalidApkException>()),
      );
      expect(calls, 1);
      expect(
        records
            .lastWhere(
              (record) => record.message.startsWith('APK validation rejected:'),
            )
            .message,
        'APK validation rejected: APK signer does not match the installed application',
      );
    },
  );

  test('application logging reaches the feedback log report', () async {
    final directory = await Directory.systemTemp.createTemp('apk-feedback-');
    addTearDown(() => directory.delete(recursive: true));
    final previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(directory);
    addTearDown(() => PathProviderPlatform.instance = previousPathProvider);
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    addTearDown(() => Logger.root.level = previousLevel);
    final appender = RotatingFileAppender(
      baseFilePath: '${directory.path}/log.txt',
    )..attachToLogger(Logger.root);
    addTearDown(appender.dispose);
    final entry = _fixtureCases.singleWhere(
      (entry) => entry['name'] == 'signer_mismatch',
    );
    final bytes = base64Decode(entry['installErrorEnvelopeBase64'] as String);
    messenger.setMockMessageHandler(
      channel.name,
      (_) async => ByteData.sublistView(Uint8List.fromList(bytes)),
    );

    await expectLater(
      installer.installApk(apk.path),
      throwsA(isA<InvalidApkException>()),
    );
    await appender.forceFlush();

    final report =
        await FeedbackService(
          githubToken: 'unused-local-test-token',
          currentSerialNumbers: () => const [],
        ).generateHtmlReport(
          FeedbackRequest(
            description: 'validation diagnostics',
            type: FeedbackType.bug,
            includeLogs: true,
            includeSystemInfo: false,
          ),
        );
    expect(
      report,
      contains(
        'APK validation rejected: APK signer does not match the installed application',
      ),
    );
  });

  test('unknown native details never enter diagnostics', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) => throw PlatformException(
        code: 'INVALID_APK',
        message: 'raw native message /private/cert',
        details: <String, Object?>{
          'valid': false,
          'code': 'injected',
          'reason': 'raw native payload /private/cert',
        },
      ),
    );
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    addTearDown(() => Logger.root.level = previousLevel);

    await expectLater(
      installer.installApk(apk.path),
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
  });
}

List<int> _byteDataBytes(ByteData data) =>
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes).toList();

List<Map<String, dynamic>> get _fixtureCases {
  final fixture = jsonDecode(
    File('test/fixtures/apk_validation_bridge.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  return (fixture['cases'] as List<dynamic>).cast<Map<String, dynamic>>();
}
