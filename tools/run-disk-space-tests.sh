#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

module_cache="$PWD/build/test-module-cache"
mkdir -p "$module_cache"
fixture=$(mktemp -d "$PWD/build/.disk-space-tests.XXXXXX")
# The tests lock a folder to check unreadable ones; unlock everything so the fixture can be deleted.
trap 'chmod -R u+rwx "$fixture" 2>/dev/null; find "$fixture" -depth -delete' EXIT
mkdir "$fixture/home" "$fixture/apps"

xcrun --sdk macosx swiftc -swift-version 6 -module-cache-path "$module_cache" \
    swift/Clero/Sources/DiskSpaceScanner.swift tools/disk-space-tests.swift \
    -o "$fixture/test"
"$fixture/test" "$fixture/home" "$fixture/apps"
