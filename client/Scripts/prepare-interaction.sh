#!/bin/bash
set -euo pipefail
client_dir="$(cd "$(dirname "$0")/.." && pwd)"
source_app="${1:-$client_dir/.build/XcodeDerivedData/Build/Products/Release/DesktopPet.app}"
test_app="$client_dir/.build/DesktopPetInteraction.app"
mkdir -p "$client_dir/../verification/T13"
/usr/bin/ditto "$source_app" "$test_app"
/usr/bin/python3 - "$test_app/Contents/Info.plist" "$client_dir/../verification/T13/interaction-current.json" <<'PY'
import plistlib
import sys
from pathlib import Path
path = Path(sys.argv[1])
data = plistlib.loads(path.read_bytes())
data.update(CFBundleIdentifier='invalid.example.DesktopPet.interaction',
            CFBundleName='雪糕交互验收', CFBundleDisplayName='雪糕交互验收',
            DesktopPetInteractionReportPath=str(Path(sys.argv[2]).resolve()))
path.write_bytes(plistlib.dumps(data))
PY
/usr/bin/codesign --force --sign - "$test_app"
printf 'Interaction verification app: %s\n' "$test_app"
