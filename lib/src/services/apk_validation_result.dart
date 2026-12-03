class ApkValidationResult {
  const ApkValidationResult._({required this.valid, required this.reason});

  final bool valid;
  final String? reason;

  static ApkValidationResult? decode(Object? value) {
    if (value is! Map<Object?, Object?> || value.length != 3) return null;
    if (!value.containsKey('valid') ||
        !value.containsKey('code') ||
        !value.containsKey('reason')) {
      return null;
    }

    final valid = value['valid'];
    final code = value['code'];
    final reason = value['reason'];
    if (valid is! bool || code is! String) return null;

    const reasons = <String, String>{
      'invalid_argument': 'APK path is required',
      'missing_file': 'APK file is missing or not a regular file',
      'empty_file': 'APK file is empty',
      'file_inspection_failed': 'APK file inspection failed',
      'archive_metadata_exception':
          'APK archive metadata lookup failed unexpectedly',
      'installed_metadata_exception':
          'Installed application metadata lookup failed unexpectedly',
      'signer_comparison_exception':
          'APK signer metadata comparison failed unexpectedly',
      'malformed_archive': 'APK archive metadata is missing or malformed',
      'wrong_package':
          'APK package identity does not match the installed application',
      'missing_signing_metadata':
          'APK does not contain signing certificate metadata',
      'installed_metadata_unavailable':
          'Installed application metadata is unavailable',
      'installed_missing_signing_metadata':
          'Installed application signing certificate metadata is missing',
      'empty_signers': 'APK has no signing certificates',
      'installed_empty_signers':
          'Installed application has no signing certificates',
      'multiple_signers':
          'APK uses multiple signers; refusing an ambiguous update',
      'ambiguous_signers': 'Installed signer metadata is ambiguous',
      'signer_mismatch': 'APK signer does not match the installed application',
      'unexpected_exception': 'Native APK validation failed unexpectedly',
    };

    if (code == 'valid') {
      return valid && reason == null
          ? const ApkValidationResult._(valid: true, reason: null)
          : null;
    }
    final expectedReason = reasons[code];
    return !valid && expectedReason != null && reason == expectedReason
        ? ApkValidationResult._(valid: false, reason: expectedReason)
        : null;
  }
}
