import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/util/temp_archive_files.dart';
import 'package:saf_stream/saf_stream.dart';
import 'package:saf_util/saf_util.dart';
import 'package:share_plus/share_plus.dart';

final Logger _log = Logger('ArchiveExport');

Uint8List zipFiles(Map<String, Uint8List> files) {
  final archive = Archive();
  files.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Future<bool> saveArchiveBytes({
  required String fileName,
  required Uint8List bytes,
  String? dialogTitle,
}) async {
  final path = await FilePicker.saveFile(
    fileName: fileName,
    dialogTitle: dialogTitle,
    bytes: bytes,
  );
  return path != null;
}

enum DeliveryOutcome { saved, cancelled }

typedef ArchiveTarget = ({String outputPath, String finalPath});

Future<void> writeArchiveToDestination({
  required String destinationPath,
  required Future<void> Function(ArchiveTarget target) writeArchive,
}) async {
  final staging = await TempArchiveDir.create('reaprime-export-');
  try {
    final staged = File(staging.filePath('archive'));
    await writeArchive((outputPath: staged.path, finalPath: destinationPath));
    if (FileSystemEntity.typeSync(destinationPath, followLinks: false) ==
        FileSystemEntityType.link) {
      await Link(destinationPath).delete();
    }
    await staged.copy(destinationPath);
  } finally {
    await staging.dispose();
  }
}

/// Delivers an archive through the native share sheet (mobile).
Future<DeliveryOutcome> shareArchive({
  required String fileName,
  required Future<void> Function(ArchiveTarget target) writeArchive,
  required Rect Function() sharePositionOrigin,
  String subject = 'Decent backup',
}) async {
  final tempDir = await TempArchiveDir.create('reaprime-native-export-');
  final file = File(tempDir.filePath(fileName));
  try {
    await writeArchive((outputPath: file.path, finalPath: file.path));
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'application/zip')],
        subject: subject,
        sharePositionOrigin: sharePositionOrigin(),
      ),
    );
    if (result.status == ShareResultStatus.dismissed) {
      await tempDir.dispose();
      return DeliveryOutcome.cancelled;
    }
    Timer(const Duration(minutes: 5), tempDir.dispose);
    return DeliveryOutcome.saved;
  } catch (_) {
    await tempDir.dispose();
    rethrow;
  }
}

/// Streams an archive into a folder chosen through the Storage Access
/// Framework, so large backups never have to be buffered in memory.
Future<DeliveryOutcome> saveArchiveToSaf({
  required String fileName,
  required Future<void> Function(
    Future<void> Function(List<int> chunk) writeChunk,
  )
  writeArchiveStream,
  void Function()? onWriteStarted,
}) async {
  final folder = await SafUtil().pickDirectory(writePermission: true);
  if (folder == null) return DeliveryOutcome.cancelled;

  final stream = SafStream();
  final info = await stream.startWriteStream(
    folder.uri,
    fileName,
    'application/zip',
    // Never overwrite an existing archive; on a collision the provider
    // creates a uniquely named document and returns its URI.
    overwrite: false,
  );
  final documentUri = info.fileResult.uri.toString();

  Object? failure;
  StackTrace? failureStack;
  try {
    onWriteStarted?.call();
    await writeArchiveStream(
      (chunk) => stream.writeChunk(
        info.session,
        chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
      ),
    );
  } catch (error, stackTrace) {
    failure = error;
    failureStack = stackTrace;
  }

  try {
    await stream.endWriteStream(info.session);
  } catch (error, stackTrace) {
    if (failure == null) {
      failure = error;
      failureStack = stackTrace;
    } else {
      _log.warning(
        'Failed to finalize the backup archive after a write failure',
        error,
        stackTrace,
      );
    }
  }

  if (failure != null) {
    try {
      await SafUtil().delete(documentUri, false);
    } catch (error, stackTrace) {
      _log.warning(
        'Failed to remove the incomplete backup archive',
        error,
        stackTrace,
      );
    }
    Error.throwWithStackTrace(failure, failureStack!);
  }
  return DeliveryOutcome.saved;
}

Future<DeliveryOutcome> deliverArchive({
  required String fileName,
  required Future<void> Function(ArchiveTarget target) writeArchive,
  String? dialogTitle,
  required Rect Function() sharePositionOrigin,
}) async {
  if (defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android) {
    return shareArchive(
      fileName: fileName,
      writeArchive: writeArchive,
      sharePositionOrigin: sharePositionOrigin,
    );
  }

  final path = await FilePicker.saveFile(
    fileName: fileName,
    dialogTitle: dialogTitle,
  );
  if (path == null) return DeliveryOutcome.cancelled;
  await writeArchiveToDestination(
    destinationPath: path,
    writeArchive: writeArchive,
  );
  return DeliveryOutcome.saved;
}
