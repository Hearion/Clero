#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir=swift/AppCleanerReplica
remains_source=${1:-$source_dir/Sources/RemainsPane.swift}
sdk=$(xcrun --sdk macosx --show-sdk-path)
module_cache="$PWD/build/leftover-attribution/module-cache"
mkdir -p "$module_cache"
fixture=$(mktemp -d "$PWD/build/.leftover-attribution-tests.XXXXXX")
trap 'find "$fixture" -depth -delete' EXIT
mkdir "$fixture/home"

sed 's/^@main$/@MainActor/' "$source_dir/Sources/Main.swift" > "$fixture/Main.swift"
sources=("$source_dir"/Sources/*.swift)
sources=("${(@)sources:#*/Sources/Main.swift}")
sources=("${(@)sources:#*/Sources/RemainsPane.swift}")
xcrun clang -isysroot "$sdk" -Wno-deprecated-declarations \
    -c "$source_dir/Native/StartupLoginBridge.c" -o "$fixture/bridge.o"
xcrun swiftc -sdk "$sdk" -parse-as-library -whole-module-optimization \
    -module-cache-path "$module_cache" \
    -framework CoreServices -I "$source_dir/Native" "${sources[@]}" "$fixture/Main.swift" "$remains_source" \
    tools/leftover-attribution-tests.swift "$fixture/bridge.o" -o "$fixture/test"
HOME="$fixture/home" CFFIXED_USER_HOME="$fixture/home" TMPDIR="$fixture" "$fixture/test" "$fixture/home"
