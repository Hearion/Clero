#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE_DIR=swift/AppCleanerReplica
SDK=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p build/scanner-location-module-cache
FIXTURES=$(mktemp -d "$PWD/build/.scanner-location-tests.XXXXXX")
trap 'find "$FIXTURES" -depth -delete' EXIT
mkdir "$FIXTURES/home"
export TMPDIR="$FIXTURES"

# Compile the real scanner with the fixture runner as the entry point.
sed 's/^@main$/@MainActor/' "$SOURCE_DIR/Sources/Main.swift" > "$FIXTURES/Main.swift"
sources=("$SOURCE_DIR"/Sources/*.swift)
sources=("${(@)sources:#*/Sources/Main.swift}")
xcrun --sdk macosx clang -isysroot "$SDK" -Wno-deprecated-declarations \
    -c "$SOURCE_DIR/Native/StartupLoginBridge.c" -o "$FIXTURES/bridge.o"
xcrun --sdk macosx swiftc -sdk "$SDK" -parse-as-library -whole-module-optimization \
    -module-cache-path "$PWD/build/scanner-location-module-cache" \
    -framework CoreServices -I "$SOURCE_DIR/Native" "${sources[@]}" "$FIXTURES/Main.swift" \
    tools/scanner-location-tests.swift "$FIXTURES/bridge.o" -o "$FIXTURES/test"
CFFIXED_USER_HOME="$FIXTURES/home" "$FIXTURES/test" "$FIXTURES"
