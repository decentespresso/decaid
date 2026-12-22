import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:reaprime/src/services/release_request.dart'
    show releaseCleanupBound;

const mirrorApkIdleTimeout = Duration(seconds: 30);
const mirrorApkTotalTimeout = Duration(minutes: 20);

enum MirrorCachedApkStatus { valid, invalid, cancelled }

final class MirrorApkTransferResult {
  const MirrorApkTransferResult({
    required this.path,
    required this.bytes,
    required this.sha256,
    required this.fromMirror,
  });

  final String path;
  final int bytes;
  final String sha256;
  final bool fromMirror;
}

final class MirrorApkTransferCancelledException implements Exception {
  const MirrorApkTransferCancelledException();

  @override
  String toString() => 'MirrorApkTransferCancelledException';
}

abstract interface class MirrorArtifactSink {
  Future<void> write(List<int> bytes);
  Future<void> flush();
  Future<void> close();
}

abstract interface class MirrorArtifactFileOperations {
  Future<FileSystemEntityType> type(String path);
  Future<MirrorArtifactSink> openPartial(String path);
  void rename(String from, String to);
  Future<void> deleteIfExists(String path);
}

final class IoMirrorArtifactSink implements MirrorArtifactSink {
  IoMirrorArtifactSink(this._file);

  final RandomAccessFile _file;

  @override
  Future<void> write(List<int> bytes) async {
    await _file.writeFrom(bytes);
  }

  @override
  Future<void> flush() => _file.flush();

  @override
  Future<void> close() => _file.close();
}

final class IoMirrorArtifactFileOperations
    implements MirrorArtifactFileOperations {
  const IoMirrorArtifactFileOperations();

  @override
  Future<FileSystemEntityType> type(String path) =>
      FileSystemEntity.type(path, followLinks: false);

  @override
  Future<MirrorArtifactSink> openPartial(String path) async =>
      IoMirrorArtifactSink(await File(path).open(mode: FileMode.write));

  @override
  void rename(String from, String to) {
    final fromFile = File(from);
    final toFile = File(to);
    if (fromFile.parent.absolute.path != toFile.parent.absolute.path) {
      throw FileSystemException(
        'Artifact rename must stay in one directory',
        from,
      );
    }
    fromFile.renameSync(to);
  }

  @override
  Future<void> deleteIfExists(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }
}

Future<MirrorCachedApkStatus> verifyCachedMirrorApk(
  File file, {
  int? expectedSize,
  String? expectedSha256,
  bool verifyDigest = true,
  bool deleteInvalid = true,
  Future<void>? abortTrigger,
  bool Function()? isCancelled,
}) async {
  var aborted = false;
  Completer<void>? waitingAbort;
  bool cancelledNow() => aborted || (isCancelled?.call() ?? false);
  void onAbort() {
    aborted = true;
    final waiting = waitingAbort;
    waitingAbort = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete();
  }

  if (abortTrigger != null) {
    abortTrigger.then<void>((_) => onAbort(), onError: (Object _) => onAbort());
    await Future<void>.value();
    if (cancelledNow()) return MirrorCachedApkStatus.cancelled;
  }

  final stat = await file.stat();
  if (cancelledNow()) return MirrorCachedApkStatus.cancelled;
  if (stat.type != FileSystemEntityType.file) {
    return MirrorCachedApkStatus.invalid;
  }
  if (stat.size <= 0 || (expectedSize != null && stat.size != expectedSize)) {
    if (deleteInvalid && expectedSize != null) {
      try {
        await file.delete();
      } catch (_) {}
    }
    return MirrorCachedApkStatus.invalid;
  }
  if (!verifyDigest || expectedSha256 == null) {
    return MirrorCachedApkStatus.valid;
  }

  final digestSink = _DigestCollector();
  final digestInput = sha256.startChunkedConversion(digestSink);
  final iterator = StreamIterator<List<int>>(file.openRead());
  var cancelled = false;
  try {
    while (true) {
      if (cancelledNow()) {
        cancelled = true;
        break;
      }
      final wait = Completer<void>();
      waitingAbort = wait;
      var stopped = false;
      var hasNext = false;
      try {
        final result = await Future.any<(bool, bool)>([
          iterator.moveNext().then<(bool, bool)>((value) => (false, value)),
          wait.future.then<(bool, bool)>((_) => (true, false)),
        ]);
        stopped = result.$1;
        hasNext = result.$2;
      } finally {
        if (identical(waitingAbort, wait)) waitingAbort = null;
      }
      if (stopped) {
        cancelled = true;
        break;
      }
      if (!hasNext) break;
      if (cancelledNow()) {
        cancelled = true;
        break;
      }
      digestInput.add(iterator.current);
    }
  } finally {
    try {
      await iterator.cancel().timeout(releaseCleanupBound);
    } catch (_) {}
    try {
      digestInput.close();
    } catch (_) {}
  }
  if (cancelled || cancelledNow()) return MirrorCachedApkStatus.cancelled;
  if (digestSink.value?.toString() != expectedSha256) {
    if (deleteInvalid) {
      try {
        await file.delete();
      } catch (_) {}
    }
    return MirrorCachedApkStatus.invalid;
  }
  return MirrorCachedApkStatus.valid;
}

final class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest event) {
    value = event;
  }

  @override
  void close() {}
}
