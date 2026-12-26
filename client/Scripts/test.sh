#!/bin/bash
set -euo pipefail
client_dir="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$client_dir/.build/ModuleCache"
care_sources=(
    "$client_dir/Sources/PetLifecycle.swift"
    "$client_dir/Sources/PetLifecycleStore.swift"
    "$client_dir/Sources/PetSync.swift"
    "$client_dir/Sources/PetCloudPairing.swift"
)
xcrun swiftc -swift-version 5 -module-cache-path "$client_dir/.build/ModuleCache" \
    "$client_dir/Sources/WindowPlacement.swift" "$client_dir/Tests/main.swift" -o "$client_dir/.build/placement-tests"
"$client_dir/.build/placement-tests"
xcrun swiftc -swift-version 5 -module-cache-path "$client_dir/.build/ModuleCache" \
    "${care_sources[@]}" \
    "$client_dir/Tests/Lifecycle/main.swift" -o "$client_dir/.build/lifecycle-tests"
"$client_dir/.build/lifecycle-tests"
xcrun swiftc -swift-version 5 -module-cache-path "$client_dir/.build/ModuleCache" \
    "$client_dir/Sources/WindowPlacement.swift" "${care_sources[@]}" \
    "$client_dir/Sources/PetBehavior.swift" "$client_dir/Tests/Behavior/main.swift" \
    -o "$client_dir/.build/behavior-tests"
"$client_dir/.build/behavior-tests"
xcrun swiftc -swift-version 5 -module-cache-path "$client_dir/.build/ModuleCache" \
    "${care_sources[@]}" "$client_dir/Tests/Care/main.swift" -o "$client_dir/.build/care-tests"
"$client_dir/.build/care-tests"
xcrun swiftc -swift-version 5 -module-cache-path "$client_dir/.build/ModuleCache" \
    "${care_sources[@]}" "$client_dir/Tests/Pairing/main.swift" -o "$client_dir/.build/pairing-tests"
"$client_dir/.build/pairing-tests"
xcrun swiftc -swift-version 5 -module-cache-path "$client_dir/.build/ModuleCache" \
    "${care_sources[@]}" "$client_dir/Sources/WindowPlacement.swift" "$client_dir/Sources/PetBehavior.swift" \
    "$client_dir/Sources/PetStatusPresentation.swift" "$client_dir/Sources/PetLoginItem.swift" \
    "$client_dir/Tests/Status/main.swift" -o "$client_dir/.build/status-tests"
"$client_dir/.build/status-tests"
/usr/bin/python3 "$client_dir/Tests/Reopen/test_gate.py"
/usr/bin/python3 "$client_dir/Tests/test_assets.py"
/usr/bin/python3 "$client_dir/Scripts/sync_assets.py"
