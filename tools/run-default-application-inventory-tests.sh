#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE_DIR=swift/AppCleanerReplica
INVENTORY_SOURCE=${1:-$SOURCE_DIR/Sources/DefaultApplicationInventory.swift}
SDK=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p build/default-application-module-cache
FIXTURES=$(mktemp -d "$PWD/build/.default-application-tests.XXXXXX")
trap 'find "$FIXTURES" -depth -delete' EXIT

# Replace the GUI entry point while preserving its inferred main-actor isolation.
sed 's/^@main$/@MainActor/' "$SOURCE_DIR/Sources/Main.swift" > "$FIXTURES/Main.swift"
sources=("$SOURCE_DIR"/Sources/*.swift)
sources=("${(@)sources:#*/Sources/Main.swift}")
sources=("${(@)sources:#*/Sources/DefaultApplicationInventory.swift}")
xcrun --sdk macosx clang -isysroot "$SDK" -Wno-deprecated-declarations \
    -c "$SOURCE_DIR/Native/StartupLoginBridge.c" -o "$FIXTURES/bridge.o"
xcrun --sdk macosx swiftc -sdk "$SDK" -parse-as-library -module-cache-path "$PWD/build/default-application-module-cache" \
    -framework CoreServices -I "$SOURCE_DIR/Native" "${sources[@]}" "$FIXTURES/Main.swift" \
    "$INVENTORY_SOURCE" tools/default-application-inventory-tests.swift "$FIXTURES/bridge.o" -o "$FIXTURES/test"
"$FIXTURES/test" "$FIXTURES"
