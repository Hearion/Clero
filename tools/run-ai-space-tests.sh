#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

module_cache="$PWD/build/test-module-cache"
mkdir -p "$module_cache"
fixture=$(mktemp -d "$PWD/build/.ai-space-tests.XXXXXX")
trap 'find "$fixture" -depth -delete' EXIT
mkdir "$fixture/home"

xcrun --sdk macosx swiftc -swift-version 6 -module-cache-path "$module_cache" \
    swift/Clero/Sources/AISpaceCatalog.swift swift/Clero/Sources/AISpaceScanner.swift swift/Clero/Sources/AISpaceProcesses.swift tools/ai-space-tests.swift \
    -o "$fixture/test"
"$fixture/test" "$fixture/home"
