#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build
fixture=$(mktemp -d "$PWD/build/.removal-history-test.XXXXXX")
destination="$fixture/destination"
source="$fixture/source"
mounted_destination=0
mounted_source=0

cleanup() {
    local detached=1
    if [[ "$mounted_source" == 1 ]] && ! hdiutil detach "$source" >/dev/null; then detached=0; fi
    if [[ "$mounted_destination" == 1 ]] && ! hdiutil detach "$destination" >/dev/null; then detached=0; fi
    if [[ "$detached" == 0 ]]; then
        print -u2 "Fixture preserved at $fixture because a volume is still mounted"
        return 1
    fi
    rm -rf "$fixture"
}
trap cleanup EXIT

mkdir "$destination" "$source"
cp tools/removal-history-tests.swift "$fixture/main.swift"
sources=swift/AppCleanerReplica/Sources
registration_source=${CLERO_LEGACY_SAFARI_REGISTRATION_SOURCE:-$sources/LegacySafariRegistration.swift}
xcrun --sdk macosx swiftc -O -whole-module-optimization \
    "$sources/RemovalHistory.swift" "$sources/CrossVolumeRestoration.swift" "$sources/DockPreferences.swift" \
    "$registration_source" "$fixture/main.swift" -o "$fixture/removal-history-tests"

hdiutil create -size 128m -fs APFS -volname "CleroRestore-${fixture##*.}" "$fixture/destination.dmg" >/dev/null
hdiutil create -size 32m -fs HFS+ -volname "CleroTrash-${fixture##*.}" "$fixture/source.dmg" >/dev/null
hdiutil attach -nobrowse -owners on -mountpoint "$destination" "$fixture/destination.dmg" >/dev/null
mounted_destination=1
hdiutil attach -nobrowse -owners on -mountpoint "$source" "$fixture/source.dmg" >/dev/null
mounted_source=1

"$fixture/removal-history-tests" "$destination" "$source" "$fixture"
