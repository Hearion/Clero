#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

module_cache="$PWD/build/test-module-cache"
mkdir -p "$module_cache"
fixture=$(mktemp -d "$PWD/build/.installer-tests.XXXXXX")
trap 'find "$fixture" -depth -delete' EXIT
mkdir "$fixture/home" "$fixture/apps"

xcrun --sdk macosx swiftc -swift-version 6 -module-cache-path "$module_cache" \
    swift/Clero/Sources/DiskSpaceScanner.swift swift/Clero/Sources/InstallerPackages.swift tools/installer-tests.swift \
    -o "$fixture/test"
"$fixture/test" "$fixture/home" "$fixture/apps"
