#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

module_cache="$PWD/build/test-module-cache"
mkdir -p "$module_cache"
fixture=$(mktemp -d "$PWD/build/.agent-leftovers-tests.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/root"

xcrun --sdk macosx swiftc -swift-version 6 -module-cache-path "$module_cache" \
    swift/Clero/Sources/AISpaceCatalog.swift swift/Clero/Sources/AISpaceScanner.swift swift/Clero/Sources/ProcessCommand.swift \
    swift/Clero/Sources/AISpaceWorktrees.swift swift/Clero/Sources/AISpaceLeftovers.swift tools/agent-leftovers-tests.swift \
    -o "$fixture/test"
"$fixture/test" "$(cd "$fixture/root" && pwd -P)"
