# Bundle approved v31 onboarding artwork

## Decision

The maintainer clarified that the prior restriction concerned PR screenshots, and explicitly approved the v31 visual assets for the public repository and release builds. The reference HTML remains private; publish only its 28 WebP image assets and their provenance. This supersedes the earlier private-only photo decision recorded in #1327.

## Scope

Restore the 14 portrait/wide pairs from the original `Decaid-Guided-Onboarding-v31.html` without re-encoding. Register `assets/onboarding/` in Flutter's asset bundle. Keep existing step mappings, crop focal points and missing-image fallback unchanged. Only Welcome currently uses the photo-led shell; bundling the catalogue does not migrate other steps.

## Verification

First reproduce missing images with bundle/decode tests and actual Welcome rendering checks. Verify all 28 files decode from Flutter's bundle, and both Welcome layouts render a decoded image rather than the fallback. Preserve negative fallback tests. Update only affected Welcome goldens after inspection. Run changed-file formatting, onboarding tests, analyzer and the full Flutter suite. Request operator permission for an M50Mini visual check; do not reset app data.
