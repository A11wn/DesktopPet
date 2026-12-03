#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../../.."
task_app="verification/T11/video_batch/.build/ConvertV2.app"
mkdir -p "$task_app/Contents/MacOS"
cat > "$task_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Convert</string>
<key>CFBundleIdentifier</key><string>local.desktop-pet.latest-alpha-convert-v2</string>
<key>CFBundleName</key><string>雪糕透明视频转换</string>
<key>CFBundleDisplayName</key><string>雪糕透明视频转换</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleShortVersionString</key><string>2.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/swiftc -O -module-cache-path /tmp/DesktopPetSwiftCache verification/T11/video_batch/convert.swift -o "$task_app/Contents/MacOS/Convert"
/usr/bin/open "$task_app"
