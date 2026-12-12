import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'encrypted_credential_store.dart';

class PrivateFileBlobStore implements SecretBlobStore {
  PrivateFileBlobStore(
    this.path, {
    this.failure = const EncryptedCredentialStoreException(),
  });

  final Exception failure;

  final String path;

  @override
  Future<Uint8List?> read() async {
    final FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(path, followLinks: false);
    } catch (_) {
      throw failure;
    }
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw failure;
    }
    try {
      return await File(path).readAsBytes();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == 2) return null;
      throw failure;
    } catch (_) {
      throw failure;
    }
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final directory = p.dirname(path);
    String? temporaryPath;
    try {
      final template = p.join(
        directory,
        '.${p.basenameWithoutExtension(path)}.XXXXXX',
      );
      final result = await Process.run('/usr/bin/mktemp', [template]);
      if (result.exitCode != 0) throw failure;
      temporaryPath = (result.stdout as String).trim();
      if (temporaryPath.isEmpty) throw failure;
      await File(temporaryPath).writeAsBytes(bytes, flush: true);
      await File(temporaryPath).rename(path);
      temporaryPath = null;
    } catch (_) {
      throw failure;
    } finally {
      if (temporaryPath != null) {
        try {
          await File(temporaryPath).delete();
        } catch (_) {}
      }
    }
  }

  @override
  Future<void> delete() async {
    final FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(path, followLinks: false);
    } catch (_) {
      throw failure;
    }
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw failure;
    }
    try {
      await File(path).delete();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == 2) {
        try {
          await Directory(p.dirname(path)).list(followLinks: false).isEmpty;
          return;
        } on FileSystemException catch (parentError) {
          if (parentError.osError?.errorCode == 2) return;
          throw failure;
        } catch (_) {
          throw failure;
        }
      }
      throw failure;
    } catch (_) {
      throw failure;
    }
  }
}
