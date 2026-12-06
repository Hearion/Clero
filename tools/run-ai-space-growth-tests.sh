#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

module_cache="$PWD/build/test-module-cache"
mkdir -p "$module_cache"
fixture=$(mktemp -d "$PWD/build/.ai-space-growth-tests.XXXXXX")
trap 'find "$fixture" -depth -delete' EXIT
mkdir "$fixture/store"

xcrun --sdk macosx swiftc -swift-version 6 -module-cache-path "$module_cache" \
    swift/Clero/Sources/AISpaceCatalog.swift swift/Clero/Sources/AISpaceScanner.swift \
    swift/Clero/Sources/AISpaceGrowth.swift tools/ai-space-growth-tests.swift \
    -o "$fixture/test"
"$fixture/test" "$fixture/store"
