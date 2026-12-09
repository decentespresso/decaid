import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/debug_feature/bengle_pilot_build.dart';

void main() {
  const tag = 'bengle-nightly-v700.0.0';
  final sha = 'a' * 64;

  BenglePilotBuild? configure({
    bool allowed = true,
    String candidateTag = tag,
    String? digest,
  }) => BenglePilotBuild.fromSettings(
    allowed: allowed,
    tag: candidateTag,
    descriptorSha256: digest ?? sha,
  );

  test('unconfigured or restricted builds do not enable the pilot', () {
    expect(configure(allowed: false), isNull);
    expect(configure(candidateTag: '', digest: ''), isNull);
    expect(configure(candidateTag: ''), isNull);
    expect(configure(digest: ''), isNull);
  });

  test(
    'only an exact Bengle prerelease tag and descriptor digest enable it',
    () {
      for (final tag in [
        'bengle-stable-v700.0.0',
        'de1-nightly-v700.0.0',
        'bengle-beta-v700.0.0',
        'bengle-nightly-v700',
      ]) {
        expect(configure(candidateTag: tag), isNull, reason: tag);
      }
      expect(configure(digest: 'z' * 64), isNull);
      expect(configure(digest: 'a' * 63), isNull);
      final pin = configure();
      expect(pin?.tag, tag);
      expect(pin?.descriptorSha256, sha);
    },
  );
}
