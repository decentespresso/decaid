import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/export/archive_export.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const safUtil = MethodChannel('saf_util');
  const safStream = MethodChannel('saf_stream');
  const folderUri =
      'content://com.android.externalstorage.documents/tree/primary%3ADownload';
  const fileUri =
      'content://com.android.externalstorage.documents/document/'
      'primary%3ADownload%2Fbackup.zip';

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(safUtil, null);
    messenger.setMockMethodCallHandler(safStream, null);
  });

  test('streams archive chunks into the selected folder', () async {
    final written = BytesBuilder();
    var started = 0;
    var ended = 0;
    var deleteCalls = 0;

    messenger.setMockMethodCallHandler(safUtil, (call) async {
      switch (call.method) {
        case 'pickDirectory':
          return {
            'uri': folderUri,
            'name': 'Download',
            'isDir': true,
            'length': 0,
            'lastModified': 0,
          };
        case 'delete':
          deleteCalls++;
          return true;
      }
      throw StateError('unexpected saf_util call ${call.method}');
    });
    messenger.setMockMethodCallHandler(safStream, (call) async {
      switch (call.method) {
        case 'startWriteStream':
          started++;
          final args = call.arguments as Map;
          expect(args['treeUri'], folderUri);
          expect(args['fileName'], 'backup.zip');
          expect(args['mime'], 'application/zip');
          // A filename collision must not overwrite an existing archive.
          expect(args['overwrite'], isFalse);
          return {'uri': fileUri, 'fileName': 'backup.zip'};
        case 'writeChunk':
          final args = call.arguments as Map;
          written.add(args['data'] as Uint8List);
          return null;
        case 'endWriteStream':
          ended++;
          return null;
      }
      throw StateError('unexpected saf_stream call ${call.method}');
    });

    var writeStarted = false;
    final outcome = await saveArchiveToSaf(
      fileName: 'backup.zip',
      onWriteStarted: () => writeStarted = true,
      writeArchiveStream: (writeChunk) async {
        await writeChunk(Uint8List.fromList([1, 2, 3]));
        await writeChunk(Uint8List.fromList([4, 5]));
      },
    );

    expect(outcome, DeliveryOutcome.saved);
    expect(started, 1);
    expect(ended, 1);
    expect(writeStarted, isTrue);
    expect(written.takeBytes(), [1, 2, 3, 4, 5]);
    expect(deleteCalls, 0);
  });

  test(
    'returns cancelled without starting a stream when no folder is picked',
    () async {
      messenger.setMockMethodCallHandler(safUtil, (call) async {
        if (call.method == 'pickDirectory') return null;
        throw StateError('unexpected saf_util call ${call.method}');
      });
      messenger.setMockMethodCallHandler(safStream, (call) async {
        throw StateError('saf_stream must not be called');
      });

      final outcome = await saveArchiveToSaf(
        fileName: 'backup.zip',
        writeArchiveStream: (writeChunk) async {
          fail('must not write');
        },
      );

      expect(outcome, DeliveryOutcome.cancelled);
    },
  );

  test('closes the stream and deletes the partial file on failure', () async {
    var ended = 0;
    String? deletedUri;
    bool? deletedIsDir;

    messenger.setMockMethodCallHandler(safUtil, (call) async {
      switch (call.method) {
        case 'pickDirectory':
          return {'uri': folderUri, 'name': 'Download', 'isDir': true};
        case 'delete':
          final args = call.arguments as Map;
          deletedUri = args['uri'] as String;
          deletedIsDir = args['isDir'] as bool;
          return true;
      }
      throw StateError('unexpected saf_util call ${call.method}');
    });
    messenger.setMockMethodCallHandler(safStream, (call) async {
      switch (call.method) {
        case 'startWriteStream':
          return {'uri': fileUri, 'fileName': 'backup.zip'};
        case 'writeChunk':
          return null;
        case 'endWriteStream':
          ended++;
          return null;
      }
      throw StateError('unexpected saf_stream call ${call.method}');
    });

    await expectLater(
      saveArchiveToSaf(
        fileName: 'backup.zip',
        writeArchiveStream: (writeChunk) async {
          await writeChunk(Uint8List.fromList([1]));
          throw StateError('network failed');
        },
      ),
      throwsA(isA<StateError>()),
    );

    expect(ended, 1);
    expect(deletedUri, fileUri);
    expect(deletedIsDir, isFalse);
  });

  test(
    'deletes the document when finalization fails after a good write',
    () async {
      var ended = 0;
      String? deletedUri;

      messenger.setMockMethodCallHandler(safUtil, (call) async {
        switch (call.method) {
          case 'pickDirectory':
            return {'uri': folderUri, 'name': 'Download', 'isDir': true};
          case 'delete':
            deletedUri = (call.arguments as Map)['uri'] as String;
            return true;
        }
        throw StateError('unexpected saf_util call ${call.method}');
      });
      messenger.setMockMethodCallHandler(safStream, (call) async {
        switch (call.method) {
          case 'startWriteStream':
            return {'uri': fileUri, 'fileName': 'backup.zip'};
          case 'writeChunk':
            return null;
          case 'endWriteStream':
            ended++;
            throw StateError('close failed');
        }
        throw StateError('unexpected saf_stream call ${call.method}');
      });

      await expectLater(
        saveArchiveToSaf(
          fileName: 'backup.zip',
          writeArchiveStream: (writeChunk) =>
              writeChunk(Uint8List.fromList([1])),
        ),
        throwsA(isA<Exception>()),
      );

      expect(ended, 1);
      expect(deletedUri, fileUri);
    },
  );

  test('keeps the write failure when finalization also fails', () async {
    var ended = 0;
    String? deletedUri;
    final writeError = StateError('write failed');

    messenger.setMockMethodCallHandler(safUtil, (call) async {
      switch (call.method) {
        case 'pickDirectory':
          return {'uri': folderUri, 'name': 'Download', 'isDir': true};
        case 'delete':
          deletedUri = (call.arguments as Map)['uri'] as String;
          return true;
      }
      throw StateError('unexpected saf_util call ${call.method}');
    });
    messenger.setMockMethodCallHandler(safStream, (call) async {
      switch (call.method) {
        case 'startWriteStream':
          return {'uri': fileUri, 'fileName': 'backup.zip'};
        case 'writeChunk':
          return null;
        case 'endWriteStream':
          ended++;
          throw StateError('close failed');
      }
      throw StateError('unexpected saf_stream call ${call.method}');
    });

    await expectLater(
      saveArchiveToSaf(
        fileName: 'backup.zip',
        writeArchiveStream: (writeChunk) async {
          await writeChunk(Uint8List.fromList([1]));
          throw writeError;
        },
      ),
      throwsA(same(writeError)),
    );

    expect(ended, 1);
    expect(deletedUri, fileUri);
  });
}
