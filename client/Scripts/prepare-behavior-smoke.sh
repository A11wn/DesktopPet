#!/bin/bash
set -euo pipefail
client_dir="$(cd "$(dirname "$0")/.." && pwd)"
source_app="${1:-$client_dir/.build/DesktopPet.app}"
test_app="$client_dir/.build/DesktopPetBehaviorSmoke.app"
report_path="${2:-$client_dir/../verification/affinity-menu/behavior-runtime.json}"
mkdir -p "$(dirname "$report_path")"
/usr/bin/ditto "$source_app" "$test_app"
/usr/bin/python3 "$client_dir/Scripts/sync_assets.py" --destination "$test_app/Contents/Resources/Animations"
/usr/bin/python3 - "$test_app/Contents/Info.plist" "$report_path" <<'PY'
import plistlib
import sys
from pathlib import Path
path = Path(sys.argv[1])
data = plistlib.loads(path.read_bytes())
for key in ('DesktopPetSmokeReportPath', 'DesktopPetSmokeDuration', 'DesktopPetLifecycleReportPath', 'DesktopPetInteractionReportPath'):
    data.pop(key, None)
data.update(CFBundleIdentifier='invalid.example.DesktopPet.behavior-smoke',
            CFBundleName='雪糕行为检查', CFBundleDisplayName='雪糕行为检查',
            DesktopPetBehaviorReportPath=str(Path(sys.argv[2]).resolve()))
path.write_bytes(plistlib.dumps(data))
PY
/usr/bin/codesign --force --sign - "$test_app"
printf 'Launch this invisible behavior and care integration check: %s\n' "$test_app"
