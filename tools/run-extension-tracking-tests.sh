#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
SDK=$(xcrun --sdk macosx --show-sdk-path)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# swiftc only accepts top-level code in main.swift when several files are
# compiled together.
cp tools/extension-tracking-tests.swift "$TMP/main.swift"
xcrun --sdk macosx swiftc -sdk "$SDK" -O \
    swift/AppCleanerReplica/Sources/ExtensionNewestTracking.swift "$TMP/main.swift" \
    -o "$TMP/extension-tracking-tests"
"$TMP/extension-tracking-tests"
