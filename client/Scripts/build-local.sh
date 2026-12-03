#!/bin/bash
set -euo pipefail
client_dir="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="$client_dir/.build"
app_dir="$build_dir/DesktopPet.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$build_dir/ModuleCache"
/usr/bin/python3 "$client_dir/Scripts/sync_assets.py" --destination "$app_dir/Contents/Resources/Animations"
cp "$client_dir/Info.plist" "$app_dir/Contents/Info.plist"
xcrun swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos13.0" \
    -module-cache-path "$build_dir/ModuleCache" \
    "$client_dir"/Sources/*.swift -o "$app_dir/Contents/MacOS/DesktopPet" \
    -framework AppKit -framework AVFoundation -framework QuartzCore
/usr/bin/codesign --force --sign - "$app_dir"
/usr/bin/codesign --verify --strict "$app_dir"
printf 'Built: %s\n' "$app_dir"
