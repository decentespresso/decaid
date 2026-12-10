#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--force" ) ]]; then
  echo "Usage: $0 [--force]" >&2
  exit 2
fi

if [[ $# -eq 0 ]] && command -v unzip >/dev/null 2>&1; then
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

# Git Bash can prepend /usr/bin ahead of GITHUB_PATH on startup.
# Reassert the fallback in each noninteractive Bash process.
activation="$shim_dir/activate.sh"
if [[ -n "${BASH_ENV:-}" && "$BASH_ENV" != "$activation" ]]; then
  printf 'source %q\n' "$BASH_ENV" > "$activation"
else
  : > "$activation"
fi
printf 'export PATH=%q:"$PATH"\n' "$shim_dir" >> "$activation"
printf 'BASH_ENV=%s\n' "$activation" >> "$GITHUB_ENV"
echo "Installed unzip compatibility wrapper using native Windows tar.exe"
