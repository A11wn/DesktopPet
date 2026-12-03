#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p .build/VideoPreview.app/Contents/MacOS
cat > .build/VideoPreview.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>VideoPreview</string><key>CFBundleIdentifier</key><string>local.desktop-pet.current-video-preview</string><key>CFBundleName</key><string>雪糕透明视频验收</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>NSHighResolutionCapable</key><true/></dict></plist>
PLIST
/usr/bin/swiftc -O Preview.swift -o .build/VideoPreview.app/Contents/MacOS/VideoPreview -framework AppKit -framework AVFoundation -framework QuartzCore -module-cache-path /tmp/DesktopPetSwiftModuleCache
/usr/bin/open .build/VideoPreview.app
