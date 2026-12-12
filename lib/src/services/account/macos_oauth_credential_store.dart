import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'encrypted_credential_store.dart';
import 'private_file_blob_store.dart';

const oauthMacOSFileName = 'decaid_account_oauth_v1.dat';
const oauthMacOSPurpose = 'decent-account-oauth-v1';

class MacOSOAuthCredentialStore extends EncryptedCredentialStore {
  MacOSOAuthCredentialStore({
    required String systemGuid,
    required String supportDirectory,
  }) : super(
         keyBytes: _keyFor(systemGuid),
         blob: PrivateFileBlobStore(
           p.join(supportDirectory, oauthMacOSFileName),
         ),
         strict: true,
       );

  static List<int> _keyFor(String systemGuid) {
    if (systemGuid.trim().isEmpty) {
      throw const EncryptedCredentialStoreException();
    }
    return sha256
        .convert(
          utf8.encode('${systemGuid}net.tadel.reaprime$oauthMacOSPurpose'),
        )
        .bytes;
  }
}
