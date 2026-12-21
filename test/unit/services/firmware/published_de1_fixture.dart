/// The public descriptor of the published `de1-stable-v1358.0.0` release, kept
/// verbatim.
///
/// It is the producer evidence the production DE1 metadata profile is tested
/// against: shape, header vocabulary and the absence of readback metadata are
/// whatever the published release states, not what a fixture invents.
const String publishedDe1Stable1358DescriptorJson = '''
{
  "schemaVersion": 1,
  "releaseTag": "de1-stable-v1358.0.0",
  "machineFamily": "de1",
  "channel": "stable",
  "releaseVersion": "1358.0.0",
  "archive": {
    "fileName": "firmware-de1-stable-v1358.0.0.zip",
    "byteLength": 464606,
    "sha256": "98ea20692112ef9eeead1566dbbb63bb4cf5f0ae11418014280d64d096d66d2a"
  },
  "manifest": {
    "schemaVersion": 1,
    "artifacts": [
      {
        "id": "de1-1358",
        "machineFamily": "de1",
        "channel": "stable",
        "supportedModels": [
          "DE1",
          "DE1Plus",
          "DE1Cafe",
          "DE1Pro",
          "DE1XL",
          "DE1XXL",
          "DE1XXXL"
        ],
        "build": 1358,
        "versionLabel": "1358",
        "imageFormat": "de1",
        "imageVariant": "normal-application",
        "imagePath": "images/fwupdate-0000000-1358.dat",
        "byteLength": 463872,
        "sha256": "ada25161ebbd661b44b3aab2c7756f42d95064a931462b3d134e8db66d198747",
        "releaseNotes": "Cold maintenance forwards requests through preheat; sleep and air-purge BLE requests allowed in refill state with no refill kit (out of water).",
        "source": {
          "repository": "tadelv/de1firmware",
          "commit": "555e59df6df540777a0f2d9a0fb2e0af6389e05d"
        },
        "header": {
          "expectedHeaderBoardMarker": 3725590529,
          "expectedBodyByteCount": 461824,
          "expectedCpuByteCount": 298880
        }
      }
    ]
  }
}
''';

const String publishedDe1Stable1358Tag = 'de1-stable-v1358.0.0';

const int publishedDe1Stable1358Build = 1358;
