#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

module_cache="$PWD/build/scan-access-report-module-cache"
mkdir -p "$module_cache"
fixture=$(mktemp -d "$PWD/build/.scan-access-report-tests.XXXXXX")
trap 'find "$fixture" -depth -delete' EXIT
mkdir "$fixture/roots"

xcrun --sdk macosx swiftc -swift-version 6 -module-cache-path "$module_cache" \
    swift/AppCleanerReplica/Sources/ScanAccessReport.swift tools/scan-access-report-tests.swift \
    -o "$fixture/test"
"$fixture/test" "$fixture/roots"
