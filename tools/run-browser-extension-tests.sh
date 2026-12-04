#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir=swift/AppCleanerReplica
sdk=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p build
fixture=$(mktemp -d "$PWD/build/.browser-extension-tests.XXXXXX")
trap 'find "$fixture" -depth -delete' EXIT
mkdir "$fixture/home"

sed 's/^@main$/@MainActor/' "$source_dir/Sources/Main.swift" > "$fixture/Main.swift"
sources=("$source_dir"/Sources/*.swift)
sources=("${(@)sources:#*/Sources/Main.swift}")
xcrun --sdk macosx clang -isysroot "$sdk" -Wno-deprecated-declarations \
    -c "$source_dir/Native/StartupLoginBridge.c" -o "$fixture/bridge.o"
xcrun --sdk macosx swiftc -sdk "$sdk" -parse-as-library -whole-module-optimization \
    -module-cache-path "$fixture/module-cache" -framework CoreServices -I "$source_dir/Native" \
    "${sources[@]}" "$fixture/Main.swift" tools/browser-extension-tests.swift "$fixture/bridge.o" -o "$fixture/test"
CFFIXED_USER_HOME="$fixture/home" TMPDIR="$fixture/" "$fixture/test" "$fixture/home"
