#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
#
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail

if [[ "$#" -ne 1 ]]; then
  printf 'Usage: bash scripts/package-macos.sh <arm64|x64>\n' >&2
  exit 1
fi
build_arch=$1
case "$build_arch" in
  arm64)
    binary_arch=arm64
    processor_name=Apple_Silicon
    ;;
  x64)
    binary_arch=x86_64
    processor_name=Intel
    ;;
  *)
    printf 'Unsupported architecture: %s. Expected arm64 or x64.\n' "$build_arch" >&2
    exit 1
    ;;
esac

: "${RUNNER_TEMP:?RUNNER_TEMP is not configured}"
: "${FLUTTER_XCODE_CODE_SIGN_IDENTITY:?The macOS signing identity is not configured}"
project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
app_path="$project_dir/build/macos/Build/Products/Release/FluffyChat.app"
if [[ ! -d "$app_path" ]]; then
  printf 'No macOS release app found in %s. Build it with Flutter first.\n' "$app_path" >&2
  exit 1
fi

package_work_dir=$(mktemp -d "$RUNNER_TEMP/fluffychat-macos-package.XXXXXX")
trap 'rm -rf "$package_work_dir"' EXIT
trap 'exit 1' HUP INT TERM

codesign --verify --deep --strict --verbose=2 "$app_path"
lipo -verify_arch "$binary_arch" "$app_path/Contents/MacOS/FluffyChat"
codesign --display --extract-certificates="$package_work_dir/certificate-" "$app_path"
actual_identity=$(openssl x509 -inform DER -in "$package_work_dir/certificate-0" \
  -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
if [[ "$actual_identity" != "$FLUTTER_XCODE_CODE_SIGN_IDENTITY" ]]; then
  printf 'The app was not signed with the configured Android signing certificate.\n' >&2
  exit 1
fi
codesign --display --requirements - "$app_path"

mkdir "$package_work_dir/image"
ditto "$app_path" "$package_work_dir/image/FluffyChat.app"
ln -s /Applications "$package_work_dir/image/Applications"
output="$project_dir/fluffychat-macos-$processor_name.dmg"
hdiutil create -ov -volname FluffyChat -srcfolder "$package_work_dir/image" \
  -format UDZO "$output"
hdiutil verify "$output"
