#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir=swift/Clero
sdk=$(xcrun --sdk macosx --show-sdk-path)
# The fixture lives outside the project: a new volume mounted below a protected folder such as
# ~/Desktop cannot use its Trash.
fixture_root="$HOME/Library/Caches/clero-tests"
mkdir -p "$fixture_root" build/test-module-cache
fixture=$(mktemp -d "$fixture_root/browser-extension-tests.XXXXXX")
mount="$fixture/volume"
mounted=0

detach() {
    hdiutil detach "$1" >/dev/null 2>&1 || hdiutil detach -force "$1" >/dev/null
}

cleanup() {
    if [[ "$mounted" == 1 ]] && ! detach "$mount"; then
        print -u2 "Fixture preserved at $fixture because its volume is still mounted"
        return 1
    fi
    find "$fixture" -depth -delete
}
trap cleanup EXIT
mkdir "$mount"

sed 's/^@main$/@MainActor/' "$source_dir/Sources/Main.swift" > "$fixture/Main.swift"
sources=("$source_dir"/Sources/*.swift)
sources=("${(@)sources:#*/Sources/Main.swift}")
xcrun --sdk macosx clang -isysroot "$sdk" -Wno-deprecated-declarations \
    -c "$source_dir/Native/StartupLoginBridge.c" -o "$fixture/bridge.o"
xcrun --sdk macosx swiftc -sdk "$sdk" -parse-as-library -whole-module-optimization \
    -module-cache-path "$PWD/build/test-module-cache" -framework CoreServices -I "$source_dir/Native" \
    "${sources[@]}" "$fixture/Main.swift" tools/browser-extension-tests.swift "$fixture/bridge.o" -o "$fixture/test"
hdiutil create -size 48m -fs HFS+ -volname "CleroSafari-${fixture##*.}" "$fixture/volume.dmg" >/dev/null
hdiutil attach -nobrowse -owners on -mountpoint "$mount" "$fixture/volume.dmg" >/dev/null
mounted=1
mkdir -p "$mount/home" "$mount/.Trashes/$(id -u)"
CFFIXED_USER_HOME="$mount/home" TMPDIR="$fixture/" "$fixture/test" "$mount/home"
