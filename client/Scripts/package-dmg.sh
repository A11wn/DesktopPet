#!/bin/bash
set -euo pipefail

if [[ $# != 2 || ! -d "$1" || "$1" != *.app || "$2" != *.dmg ]]; then
    echo "Usage: $0 INPUT.app OUTPUT.dmg" >&2
    exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd -P)"
app="$(cd "$1" && pwd -P)"
output_parent="$(/usr/bin/python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$(dirname "$2")")"
output="$output_parent/$(basename "$2")"
if [[ "$output_parent/" == "$app/"* || -e "$output" || -L "$output" ]]; then
    echo "Choose a new output path outside the input app: $output" >&2
    exit 1
fi
mkdir -p "$output_parent"

identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [[ "$identifier" != "invalid.example.DesktopPet" ]]; then
    echo "The input must be the DesktopPet app bundle." >&2
    exit 1
fi
/usr/bin/codesign --verify --deep --strict "$app"
project_icon="$script_dir/../Installer/Xuegao.icns"
if ! icon_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$app/Contents/Info.plist" 2>/dev/null)" ||
    [[ "$icon_name" != "Xuegao.icns" ]] || ! cmp -s "$project_icon" "$app/Contents/Resources/$icon_name"; then
    echo "Rebuild DesktopPet from the current Xcode project to include its application icon." >&2
    exit 1
fi

# Keep the working image on the output filesystem for atomic, no-replace publication.
work="$(mktemp -d "$output_parent/.pet-dmg.XXXXXXXX")"
mountpoint="$work/verify"
mounted=false
cleanup() {
    if [[ "$mounted" == true ]] && ! /usr/bin/hdiutil detach "$mountpoint"; then
        echo "Could not eject $mountpoint. Working files retained at $work." >&2
        return
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
stage="$work/source"
mkdir "$stage"
/usr/bin/ditto "$app" "$stage/雪糕.app"
/usr/bin/codesign --verify --deep --strict "$stage/雪糕.app"
ln -s /Applications "$stage/Applications"
cp "$script_dir/../Installer/FinderLayout.dsstore" "$stage/.DS_Store"
cp "$project_icon" "$stage/.VolumeIcon.icns"

# The Finder layout places the app on the left and Applications on the right.
# Copy natively to HFS+ to preserve code-signing metadata and notarization tickets.
/usr/bin/hdiutil create -srcfolder "$stage" -fs HFS+ -format UDRW \
    -volname '将雪糕拖入右侧的应用程序文件夹' "$work/writable.dmg"
mkdir "$mountpoint"
/usr/bin/hdiutil attach -readwrite -nobrowse -mountpoint "$mountpoint" "$work/writable.dmg"
mounted=true
/usr/bin/xcrun SetFile -a C "$mountpoint"
/usr/bin/hdiutil detach "$mountpoint"
mounted=false
/usr/bin/hdiutil convert "$work/writable.dmg" -format UDZO -o "$work/installer.dmg"
/usr/bin/hdiutil verify "$work/installer.dmg"
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$work/installer.dmg"
mounted=true
/usr/bin/codesign --verify --deep --strict "$mountpoint/雪糕.app"
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
cmp "$stage/.DS_Store" "$mountpoint/.DS_Store"
cmp "$stage/.VolumeIcon.icns" "$mountpoint/.VolumeIcon.icns"
cmp "$project_icon" "$mountpoint/雪糕.app/Contents/Resources/$icon_name"
[[ "$(/usr/bin/xcrun GetFileInfo -aC "$mountpoint")" == 1 ]]
/usr/bin/hdiutil detach "$mountpoint"
mounted=false

# Finder reads a closed file's custom icon from its resource fork.
printf '%s\n' "read 'icns' (-16455) \".VolumeIcon.icns\";" > "$stage/outer-icon.r"
/usr/bin/xcrun Rez -append -o "$work/installer.dmg" "$stage/outer-icon.r"
/usr/bin/xcrun SetFile -a C "$work/installer.dmg"
[[ "$(/usr/bin/xcrun GetFileInfo -aC "$work/installer.dmg")" == 1 && -s "$work/installer.dmg/..namedfork/rsrc" ]]
/usr/bin/python3 -c 'import os, sys; os.link(sys.argv[1], sys.argv[2])' "$work/installer.dmg" "$output"
printf 'DMG: %s\n' "$output"
