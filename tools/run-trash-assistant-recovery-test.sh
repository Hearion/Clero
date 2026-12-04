#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir="$PWD/swift/AppCleanerReplica"
sdk=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p build
fixture=$(mktemp -d "$PWD/build/.trash-assistant-test.XXXXXX")
mount="$fixture/volume"
parent="$fixture/Receiver.app"
assistant="$parent/Contents/Library/LoginItems/Assistant.app"
assistant_pid=
mounted=0

cleanup() {
    if [[ -n "$assistant_pid" ]]; then
        kill "$assistant_pid" 2>/dev/null || true
        wait "$assistant_pid" 2>/dev/null || true
    fi
    if [[ "$mounted" == 1 ]] && ! hdiutil detach "$mount" >/dev/null; then
        print -u2 "Fixture preserved at $fixture because its volume is still mounted"
        return 1
    fi
    if [[ -f "$fixture/assistant.log" ]]; then cat "$fixture/assistant.log"; fi
    rm -rf "$fixture"
}
trap cleanup EXIT

mkdir -p "$fixture/src" "$mount" "$parent/Contents/MacOS" "$assistant/Contents/MacOS"
cp "$source_dir"/Sources/*.swift "$fixture/src/"
# Replace the entry point, restrict the watcher to the isolated volume, hide
# the test notice, and keep ticket files inside the fixture. The delegate's
# handoff state, volume validation and queue logic are production code.
sed -i '' '/^@main$/,$d' "$fixture/src/Main.swift"
sed -i '' 's/\[Location(folder: Self.folder)\] + Self.externalLocations()/[Location(folder: TrashAssistantFixture.trash)]/' "$fixture/src/AppRemovalReview.swift"
sed -i '' '/notice.orderFrontRegardless()/d' "$fixture/src/TrashAssistant.swift"
sed -i '' -e 's/let base = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)/let base = TrashAssistantFixture.root/' \
    -e '/^            \.resolvingSymlinksInPath()$/d' "$fixture/src/TrashAssistantHandoff.swift"
cat tools/trash-assistant-recovery-test.swift >> "$fixture/src/TrashAssistant.swift"

xcrun --sdk macosx clang -isysroot "$sdk" -Wno-deprecated-declarations \
    -c "$source_dir/Native/StartupLoginBridge.c" -o "$fixture/bridge.o"
xcrun --sdk macosx swiftc -sdk "$sdk" -parse-as-library -whole-module-optimization -framework CoreServices \
    -I "$source_dir/Native" "$fixture"/src/*.swift "$fixture/bridge.o" -o "$parent/Contents/MacOS/Fixture"
cp "$parent/Contents/MacOS/Fixture" "$assistant/Contents/MacOS/Fixture"
for app in "$parent" "$assistant"; do
    cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>local.clero.test.$(basename "$app" .app).${fixture##*.}</string>
    <key>CFBundleExecutable</key><string>Fixture</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSBackgroundOnly</key><true/>
</dict></plist>
EOF
done
codesign --force --sign - "$assistant"
codesign --force --sign - "$parent"
codesign --verify --deep --strict "$parent"

hdiutil create -size 32m -fs HFS+ -volname "CleroRelay-${fixture##*.}" "$fixture/volume.dmg" >/dev/null
hdiutil attach -nobrowse -owners on -mountpoint "$mount" "$fixture/volume.dmg" >/dev/null
mounted=1
mkdir -p "$mount/.Trashes/$(id -u)/RelayTarget.app"
"$assistant/Contents/MacOS/Fixture" > "$fixture/assistant.log" 2>&1 &
assistant_pid=$!
wait "$assistant_pid"
assistant_pid=
