#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE_DIR=swift/AppCleanerReplica
MAIN_SOURCE=${1:-$SOURCE_DIR/Sources/Main.swift}
SDK=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p build/app-discovery-module-cache
FIXTURES=$(mktemp -d "$PWD/build/.app-discovery-tests.XXXXXX")
trap 'find "$FIXTURES" -depth -delete' EXIT
mkdir "$FIXTURES/home"
export TMPDIR="$FIXTURES"

# Replace the GUI entry point while preserving its inferred main-actor isolation.
sed 's/^@main$/@MainActor/' "$MAIN_SOURCE" > "$FIXTURES/Main.swift"
sources=("$SOURCE_DIR"/Sources/*.swift)
sources=("${(@)sources:#*/Sources/Main.swift}")
xcrun --sdk macosx clang -isysroot "$SDK" -Wno-deprecated-declarations \
    -c "$SOURCE_DIR/Native/StartupLoginBridge.c" -o "$FIXTURES/bridge.o"
xcrun --sdk macosx swiftc -sdk "$SDK" -parse-as-library -module-cache-path "$PWD/build/app-discovery-module-cache" \
    -framework CoreServices -I "$SOURCE_DIR/Native" "${sources[@]}" "$FIXTURES/Main.swift" \
    tools/app-discovery-tests.swift "$FIXTURES/bridge.o" -o "$FIXTURES/test"
HOME="$FIXTURES/home" CFFIXED_USER_HOME="$FIXTURES/home" "$FIXTURES/test" "$FIXTURES/home"
