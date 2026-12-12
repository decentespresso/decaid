import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/encrypted_credential_store.dart';
import 'package:reaprime/src/services/account/private_file_blob_store.dart';
import 'package:reaprime/src/services/account/lazy_credential_store.dart';

const githubPatFileName = 'github_pat_secure_storage_v1.dat';
const githubPatPurpose = 'github-personal-access-token-v1';
const githubPatBundleId = 'net.tadel.reaprime';

class GithubPatFileCredentialStore implements CredentialStore {
  final String filePath;
  final EncryptedCredentialStore _store;

  GithubPatFileCredentialStore({
    required String systemGuid,
    required String supportDirectory,
  }) : filePath = p.join(supportDirectory, githubPatFileName),
       _store = EncryptedCredentialStore(
         keyBytes: _keyFor(systemGuid),
         blob: PrivateFileBlobStore(
           p.join(supportDirectory, githubPatFileName),
           failure: const GithubPatStorageException(),
         ),
         strict: true,
       );

  static List<int> _keyFor(String systemGuid) {
    if (systemGuid.trim().isEmpty) {
      throw const GithubPatStorageException();
    }
    return sha256
        .convert(utf8.encode('$systemGuid$githubPatBundleId$githubPatPurpose'))
        .bytes;
  }

  @override
  Future<String?> read({required String key}) => _store.read(key: key);

  @override
  Future<void> write({required String key, required String value}) =>
      _store.write(key: key, value: value);

  @override
  Future<void> delete({required String key}) => _store.delete(key: key);
}

class GithubPatStorageException implements Exception {
  const GithubPatStorageException();

  @override
  String toString() => 'GitHub credential storage is unavailable.';
}

Future<CredentialStore> createGithubPatCredentialStore({
  String? systemGuid,
  String? supportDirectory,
}) async {
  final guid = systemGuid ?? (await DeviceInfoPlugin().macOsInfo).systemGUID;
  if (guid == null || guid.trim().isEmpty) {
    throw const GithubPatStorageException();
  }
  final directory =
      supportDirectory ?? (await getApplicationSupportDirectory()).path;
  return GithubPatFileCredentialStore(
    systemGuid: guid,
    supportDirectory: directory,
  );
}

CredentialStore createDefaultGithubCredentialStore({
  required CredentialStore secureStore,
  Future<CredentialStore> Function()? create,
}) {
  if (!Platform.isMacOS) return secureStore;
  return LazyCredentialStore(create ?? createGithubPatCredentialStore);
}
