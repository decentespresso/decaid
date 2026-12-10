#!/usr/bin/env bash
set -euo pipefail

if command -v unzip >/dev/null 2>&1; then
  echo "Using existing unzip: $(command -v unzip)"
  exit 0
fi

tar_exe="$(cygpath -u "$WINDIR")/System32/tar.exe"
if [[ ! -x "$tar_exe" ]]; then
  echo "Native Windows tar.exe is unavailable: $tar_exe" >&2
  exit 1
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
shim_dir="$(cygpath -u "$RUNNER_TEMP")/decaid-ci-bin"
mkdir -p "$shim_dir"
cp "$script_dir/windows-unzip" "$shim_dir/unzip"
chmod +x "$shim_dir/unzip"
cygpath -aw "$shim_dir" >> "$GITHUB_PATH"
echo "Installed unzip compatibility wrapper using native Windows tar.exe"
