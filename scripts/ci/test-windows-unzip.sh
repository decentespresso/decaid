#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
root="$(mktemp -d "$(cygpath -u "$RUNNER_TEMP")/decaid zip.XXXXXX")"
trap 'rm -rf -- "$root"' EXIT

archive="$root/fixture archive.zip"
python - "$(cygpath -aw "$archive")" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("nested dir/payload.txt", b"fixture payload")
PY

verify_extraction() {
  local extractor="$1"
  local destination="$2"
  mkdir -p "$destination"
  "$extractor" -q -o "$archive" -d "$destination"
  [[ "$(cat "$destination/nested dir/payload.txt")" == "fixture payload" ]]
  printf 'stale' > "$destination/nested dir/payload.txt"
  "$extractor" -q -o "$archive" -d "$destination"
  [[ "$(cat "$destination/nested dir/payload.txt")" == "fixture payload" ]]
}

shim="$root/unzip"
cp "$script_dir/windows-unzip" "$shim"
chmod +x "$shim"
verify_extraction "$shim" "$root/shim overwrite"
verify_extraction "$(command -v unzip)" "$root/active overwrite"

mkdir -p "$root/shim fresh" "$root/active fresh"
"$shim" -q "$archive" -d "$root/shim fresh"
unzip -q "$archive" -d "$root/active fresh"
[[ "$(cat "$root/shim fresh/nested dir/payload.txt")" == "fixture payload" ]]
[[ "$(cat "$root/active fresh/nested dir/payload.txt")" == "fixture payload" ]]

printf 'existing' > "$root/shim fresh/nested dir/payload.txt"
if "$shim" -q "$archive" -d "$root/shim fresh"; then
  echo "Native tar skipped an existing file without error"
fi
[[ "$(cat "$root/shim fresh/nested dir/payload.txt")" == "existing" ]]

if "$shim" -q "$root/missing.zip" -d "$root/shim fresh"; then
  echo "Missing archive unexpectedly succeeded" >&2
  exit 1
fi
if "$shim" -l "$archive"; then
  echo "Unsupported invocation unexpectedly succeeded" >&2
  exit 1
fi

mkdir -p "$root/existing bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$root/existing bin/unzip"
chmod +x "$root/existing bin/unzip"
: > "$root/path-output"
PATH="$root/existing bin:$PATH" GITHUB_PATH="$root/path-output" \
  bash "$script_dir/ensure-windows-unzip.sh"
[[ ! -s "$root/path-output" ]]

echo "Windows ZIP extraction checks passed"
