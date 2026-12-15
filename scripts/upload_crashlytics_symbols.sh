#!/bin/bash
set -e

if [ "${CONFIGURATION}" = "Debug" ]; then
  echo "note: skipping Crashlytics symbol upload for Debug build"
  exit 0
fi

PATH="${PATH}:$FLUTTER_ROOT/bin:${PUB_CACHE}/bin:$HOME/.pub-cache/bin"

PATH_TO_CRASHLYTICS_UPLOAD_SCRIPT=""

PLATFORM_FLAG="${1:-ios}"
for root in \
  "${BUILD_DIR%/Build/*}" \
  "${BUILD_ROOT%/Build/*}" \
  "${OBJROOT%/Build/*}" \
  "${SYMROOT%/Build/*}" \
  "${PROJECT_DIR%/*}/build/$PLATFORM_FLAG" \
  "${SRCROOT%/*}/build/$PLATFORM_FLAG"; do
  [ -n "$root" ] || continue
  candidate="$root/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/run"
  if [ -f "$candidate" ]; then
    PATH_TO_CRASHLYTICS_UPLOAD_SCRIPT="$candidate"
    break
  fi
done

if [ -z "$PATH_TO_CRASHLYTICS_UPLOAD_SCRIPT" ] || [ ! -f "$PATH_TO_CRASHLYTICS_UPLOAD_SCRIPT" ]; then
  echo "error: firebase-ios-sdk Crashlytics 'run' script not found in SPM SourcePackages." >&2
  echo "  BUILD_DIR=$BUILD_DIR" >&2
  echo "  BUILD_ROOT=$BUILD_ROOT" >&2
  exit 1
fi

flutterfire upload-crashlytics-symbols \
  --upload-symbols-script-path="$PATH_TO_CRASHLYTICS_UPLOAD_SCRIPT" \
  --platform="$PLATFORM_FLAG" \
  --apple-project-path="${SRCROOT}" \
  --env-platform-name="${PLATFORM_NAME}" \
  --env-configuration="${CONFIGURATION}" \
  --env-project-dir="${PROJECT_DIR}" \
  --env-built-products-dir="${BUILT_PRODUCTS_DIR}" \
  --env-dwarf-dsym-folder-path="${DWARF_DSYM_FOLDER_PATH}" \
  --env-dwarf-dsym-file-name="${DWARF_DSYM_FILE_NAME}" \
  --env-infoplist-path="${INFOPLIST_PATH}" \
  --default-config=default
