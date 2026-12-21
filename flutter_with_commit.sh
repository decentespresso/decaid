#!/usr/bin/env bash
set -e

if [ -f .env.dev ]; then
  set -a
  source .env.dev
  set +a
fi

COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)
COMMIT_SHORT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
BUILD_TIME=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

FEEDBACK_TOKEN_DEFINE=()
if [ -n "$FEEDBACK_TOKEN" ]; then
  FEEDBACK_TOKEN_DEFINE=(--dart-define=GITHUB_FEEDBACK_TOKEN="$FEEDBACK_TOKEN")
fi

TAG=$(git describe --tags --abbrev=0 2>/dev/null || echo "")
if [ -z "$TAG" ]; then
  VERSION="0.0.0-dev"
else
  VERSION="${TAG#v}"
fi

BUILD_NUMBER=$(git rev-list --count origin/main 2>/dev/null || echo "1")

BUILD_NAME="${VERSION%%-*}"

SKIP_SKINS=false
FILTERED_ARGS=()
for arg in "$@"; do
  if [ "$arg" = "--skip-skins" ]; then
    SKIP_SKINS=true
  else
    FILTERED_ARGS+=("$arg")
  fi
done
set -- "${FILTERED_ARGS[@]}"

if [ $# -lt 1 ]; then
  echo "Usage: $0 [--skip-skins] <flutter command> [arguments...]"
  exit 1
fi

COMMAND="$1"
shift

EXTRA_ARGS=("$@")

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -d "$SCRIPT_DIR/scripts" ]; then
  FETCH_AUTO_FLOW_CAL="$SCRIPT_DIR/scripts/fetch_auto_flow_cal_plugin.py"
  if [ ! -f "$FETCH_AUTO_FLOW_CAL" ]; then
    echo "Error: missing $FETCH_AUTO_FLOW_CAL" >&2
    exit 1
  fi
  PYTHON_BIN=""
  for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1 &&
       "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then
      PYTHON_BIN="$candidate"
      break
    fi
  done
  if [ -z "$PYTHON_BIN" ]; then
    echo "Error: Python 3.8 or newer is required to fetch the pinned Auto Flow Calibration plugin" >&2
    exit 1
  fi
  if ! "$PYTHON_BIN" "$FETCH_AUTO_FLOW_CAL"; then
    echo "Error: failed to acquire the pinned Auto Flow Calibration plugin" >&2
    exit 1
  fi
fi
if [ "$SKIP_SKINS" = true ]; then
  echo "Skipping skin bundling (--skip-skins)"
elif [ -f "$SCRIPT_DIR/bundle_skins.sh" ]; then
  echo "Bundling skins..."
  bash "$SCRIPT_DIR/bundle_skins.sh"
fi

if [ "$COMMAND" = "build" ]; then
    if [ ${#EXTRA_ARGS[@]} -lt 1 ]; then
      echo "Error: flutter build requires a target (e.g., macos)"
      exit 1
    fi

    TARGET="${EXTRA_ARGS[0]}"
    REMAINDER=("${EXTRA_ARGS[@]:1}")

    flutter build "$TARGET" \
      --build-name="$BUILD_NAME" \
      --build-number="$BUILD_NUMBER" \
      --dart-define=COMMIT="$COMMIT" \
      --dart-define=COMMIT_SHORT="$COMMIT_SHORT" \
      --dart-define=BRANCH="$BRANCH" \
      --dart-define=BUILD_TIME="$BUILD_TIME" \
      --dart-define=VERSION="$VERSION" \
      --dart-define=BUILD_NUMBER="$BUILD_NUMBER" \
      "${FEEDBACK_TOKEN_DEFINE[@]}" \
      "${REMAINDER[@]}"

    exit $?
fi

exec flutter "$COMMAND" \
  --dart-define=COMMIT="$COMMIT" \
  --dart-define=COMMIT_SHORT="$COMMIT_SHORT" \
  --dart-define=BRANCH="$BRANCH" \
  --dart-define=BUILD_TIME="$BUILD_TIME" \
  --dart-define=VERSION="$VERSION" \
  --dart-define=BUILD_NUMBER="$BUILD_NUMBER" \
  "${FEEDBACK_TOKEN_DEFINE[@]}" \
  "${EXTRA_ARGS[@]}"
