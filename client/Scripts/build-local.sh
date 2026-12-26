#!/bin/bash
set -euo pipefail
client_dir="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="$client_dir/.build"
app_dir="$build_dir/DesktopPet.app"

# Use the same dependency, target sources, processed Info.plist and embed phase
# as Xcode. The local ad-hoc build stays runnable without a Developer ID.
xcodebuild -quiet -project "$client_dir/DesktopPet.xcodeproj" -scheme DesktopPet \
    -configuration Release -derivedDataPath "$build_dir/LocalDerivedData" \
    "CONFIGURATION_BUILD_DIR=$build_dir" "ARCHS=$(uname -m)" \
    CODE_SIGN_IDENTITY=- build
/usr/bin/codesign --verify --deep --strict "$app_dir"
printf 'Built: %s\n' "$app_dir"
