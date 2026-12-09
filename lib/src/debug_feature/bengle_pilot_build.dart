import 'package:reaprime/src/debug_feature/firmware_managed_install.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

typedef FirmwareManagedInstallBindingBuilder =
    FirmwareManagedInstallBinding? Function(De1Interface machine);

final class BenglePilotBuild {
  const BenglePilotBuild._(this.tag, this.descriptorSha256);

  static final _sha256 = RegExp(r'^[0-9a-f]{64}$');

  final String tag;
  final String descriptorSha256;

  static BenglePilotBuild? fromSettings({
    required bool allowed,
    required String tag,
    required String descriptorSha256,
  }) {
    if (!allowed ||
        descriptorSha256.length != 64 ||
        !_sha256.hasMatch(descriptorSha256)) {
      return null;
    }
    final FirmwareReleaseTag parsed;
    try {
      parsed = FirmwareReleaseTag.parse(tag);
    } on FirmwareReleaseFormatException {
      return null;
    }
    if (parsed.family != FirmwareReleaseFamily.bengle ||
        parsed.channel != FirmwareReleaseChannel.nightly) {
      return null;
    }
    return BenglePilotBuild._(tag, descriptorSha256);
  }
}
