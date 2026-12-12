import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/github_credentials.dart';

void main() {
  test(
    'PAT storage uses isolated Android and non-synchronizing Apple options',
    () {
      expect(
        githubPatAndroidOptions.toMap()['sharedPreferencesName'],
        githubPatAndroidSharedPreferencesName,
      );
      expect(
        githubPatAndroidOptions.toMap()['preferencesKeyPrefix'],
        githubPatAndroidKeyPrefix,
      );
      expect(
        githubPatAndroidOptions.toMap()['migrateOnAlgorithmChange'],
        'true',
      );
      expect(
        githubPatIosOptions.accessibility,
        KeychainAccessibility.first_unlock_this_device,
      );
      expect(githubPatIosOptions.synchronizable, isFalse);
    },
  );

  test(
    'Android manifest and backup rules exclude only PAT and OAuth preferences',
    () {
      const prefsFile = 'decaid_github_pat.xml';
      const expectedExclusions = {
        prefsFile,
        'decaid_account_oauth.xml',
        'decaid_account_oauth.xml.bak',
        'FlutterSecureKeyStorage:decaid_account_oauth.xml',
        'FlutterSecureKeyStorage:decaid_account_oauth.xml.bak',
        'FlutterSecureStorageConfiguration:decaid_account_oauth.xml',
        'FlutterSecureStorageConfiguration:decaid_account_oauth.xml.bak',
      };
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      final legacyRules = File(
        'android/app/src/main/res/xml/github_pat_backup_rules.xml',
      ).readAsStringSync();
      final extractionRules = File(
        'android/app/src/main/res/xml/github_pat_data_extraction_rules.xml',
      ).readAsStringSync();

      expect(
        manifest,
        contains('android:fullBackupContent="@xml/github_pat_backup_rules"'),
      );
      expect(
        manifest,
        contains(
          'android:dataExtractionRules="@xml/github_pat_data_extraction_rules"',
        ),
      );
      expect(
        legacyRules,
        contains('<exclude domain="sharedpref" path="$prefsFile" />'),
      );
      expect(
        extractionRules,
        contains('<exclude domain="sharedpref" path="$prefsFile" />'),
      );
      expect(legacyRules, contains('<full-backup-content>'));
      expect(extractionRules, contains('<cloud-backup>'));
      expect(extractionRules, contains('<device-transfer>'));
      expect(_excludedPaths(legacyRules), expectedExclusions);
      expect(
        RegExp(r'<exclude\b').allMatches(legacyRules),
        hasLength(expectedExclusions.length),
      );
      final extractionSections = RegExp(
        r'<(cloud-backup|device-transfer)>([\s\S]*?)</\1>',
      ).allMatches(extractionRules).toList();
      expect(extractionSections, hasLength(2));
      for (final section in extractionSections) {
        expect(_excludedPaths(section.group(2)!), expectedExclusions);
        expect(
          RegExp(r'<exclude\b').allMatches(section.group(2)!),
          hasLength(expectedExclusions.length),
        );
      }
      expect(
        RegExp(r'<exclude\b').allMatches(extractionRules),
        hasLength(expectedExclusions.length * 2),
      );
    },
  );

  test('Decent account storage defaults remain unchanged', () {
    final store = File('lib/src/services/account/credential_store.dart')
        .readAsStringSync();
    final factory = File(
      'lib/src/services/account/credential_store_factory.dart',
    ).readAsStringSync();

    expect(store, contains('AndroidOptions(migrateOnAlgorithmChange: true)'));
    expect(factory, contains('return SecureCredentialStore();'));
    expect(store, isNot(contains(githubPatAndroidSharedPreferencesName)));
    expect(factory, isNot(contains(githubPatAndroidSharedPreferencesName)));
  });

  test('PAT file creation uses an absolute same-directory mktemp template', () {
    final github = File('lib/src/services/github_credential_store.dart')
        .readAsStringSync();
    expect(github, contains('blob: PrivateFileBlobStore('));
    final source = File('lib/src/services/account/private_file_blob_store.dart')
        .readAsStringSync();
    final mktemp = source.indexOf("Process.run('/usr/bin/mktemp'");
    final write = source.indexOf('writeAsBytes(bytes');
    expect(mktemp, greaterThanOrEqualTo(0));
    expect(write, greaterThan(mktemp));
    final normalized = source.replaceAll(RegExp(r'\s+'), ' ');
    expect(
      normalized,
      contains(
        r"final template = p.join( directory, '.${p.basenameWithoutExtension(path)}.XXXXXX', );",
      ),
    );
    expect(source, contains("Process.run('/usr/bin/mktemp', [template])"));
  });

  test('macOS PAT storage does not require a keychain entitlement', () {
    for (final path in [
      'macos/Runner/DebugProfile.entitlements',
      'macos/Runner/Release.entitlements',
    ]) {
      final entitlements = File(path).readAsStringSync();
      expect(entitlements, isNot(contains('keychain-access-groups')));
    }
  });
}

Set<String> _excludedPaths(String xml) =>
    RegExp(r'<exclude domain="sharedpref" path="([^"]+)" />')
        .allMatches(xml)
        .map((match) => match.group(1)!)
        .toSet();
