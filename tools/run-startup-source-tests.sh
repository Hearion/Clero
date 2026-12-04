#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir=swift/AppCleanerReplica
sdk=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p build/startup-source-module-cache
fixture=$(mktemp -d "$PWD/build/.startup-source-tests.XXXXXX")
trap 'find "$fixture" -depth -delete' EXIT
mkdir "$fixture/home"

# Keep the catalog and action code intact while replacing the GUI entry point.
sed 's/^@main$/@MainActor/' "$source_dir/Sources/Main.swift" > "$fixture/Main.swift"
sources=("$source_dir"/Sources/*.swift)
sources=("${(@)sources:#*/Sources/Main.swift}")
xcrun --sdk macosx clang -isysroot "$sdk" -Wno-deprecated-declarations \
    -c "$source_dir/Native/StartupLoginBridge.c" -o "$fixture/bridge.o"
xcrun --sdk macosx swiftc -sdk "$sdk" -parse-as-library -whole-module-optimization \
    -module-cache-path "$PWD/build/startup-source-module-cache" \
    -framework CoreServices -I "$source_dir/Native" "${sources[@]}" "$fixture/Main.swift" \
    tools/startup-source-tests.swift "$fixture/bridge.o" -o "$fixture/test"
HOME="$fixture/home" CFFIXED_USER_HOME="$fixture/home" "$fixture/test" "$fixture/home"
