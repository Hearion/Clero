#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir="$PWD/swift/Clero"
sdk=$(xcrun --sdk macosx --show-sdk-path)
# The fixture lives outside the project: a new volume mounted below a protected folder such as
# ~/Desktop cannot use its Trash.
fixture_root="$HOME/Library/Caches/clero-tests"
mkdir -p "$fixture_root"
fixture=$(mktemp -d "$fixture_root/trash-assistant-test.XXXXXX")
mount="$fixture/volume"
parent="$fixture/Receiver.app"
assistant="$parent/Contents/Library/LoginItems/CleroTrashAssistant.app"
parent_id="local.clero.test.receiver.${fixture##*.}"
assistant_id="$parent_id.assistant"
assistant_pid=
registered=0
mounted=0

detach() {
    hdiutil detach "$1" >/dev/null 2>&1 || hdiutil detach -force "$1" >/dev/null
}

cleanup() {
    if [[ "$registered" == 1 ]] && ! "$parent/Contents/MacOS/Fixture" --unregister; then
        print -u2 "Could not unregister the isolated login item $assistant_id. Fixture preserved at $fixture"
        return 1
    fi
    if [[ -n "$assistant_pid" ]]; then
        kill "$assistant_pid" 2>/dev/null || true
        wait "$assistant_pid" 2>/dev/null || true
    fi
    if [[ "$mounted" == 1 ]] && ! detach "$mount"; then
        print -u2 "Fixture preserved at $fixture because its volume is still mounted"
        return 1
    fi
    if [[ -f "$fixture/assistant.log" ]]; then cat "$fixture/assistant.log"; fi
    rm -rf "$fixture"
}
trap cleanup EXIT

mkdir -p "$fixture/src" "$mount" "$parent/Contents/MacOS" "$assistant/Contents/MacOS"
cp "$source_dir"/Sources/*.swift "$fixture/src/"
# Use isolated bundle IDs, Trash, associated files, history, and ticket storage.
# The Service Management calls, watcher, inspection, and handoff are production code.
sed -i '' '/^@main$/,$d' "$fixture/src/Main.swift"
sed -i '' 's|serviceRoots + darwinServiceRoots() {|[(TrashAssistantFixture.preferencesFolder.path, "偏好设置")] {|' "$fixture/src/Main.swift"
sed -i '' "s/local\.clero\.trashassistant/$assistant_id/g" "$fixture/src/BackgroundAssistantService.swift"
sed -i '' 's|let home = FileManager.default.homeDirectoryForCurrentUser|let home = TrashAssistantFixture.root|' "$fixture/src/RemovalHistory.swift"
sed -i '' 's/\[Location(folder: Self.folder)\] + Self.externalLocations()/[Location(folder: TrashAssistantFixture.trash)]/' "$fixture/src/AppRemovalReview.swift"
sed -i '' '/notice.orderFrontRegardless()/d' "$fixture/src/TrashAssistant.swift"
sed -i '' -e 's/let base = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)/let base = TrashAssistantFixture.root/' \
    -e '/^            \.resolvingSymlinksInPath()$/d' "$fixture/src/TrashAssistantHandoff.swift"
# A pattern that stops matching would leave the test on the real history, Trash, or ticket folder.
isolated() {
    grep -qF -- "$2" "$fixture/src/$1" || { print -u2 "Fixture isolation no longer applies to $1: $2"; exit 1; }
}
isolated Main.swift '[(TrashAssistantFixture.preferencesFolder.path, "偏好设置")] {'
isolated BackgroundAssistantService.swift "\"$assistant_id\""
isolated RemovalHistory.swift 'let home = TrashAssistantFixture.root'
isolated AppRemovalReview.swift '[Location(folder: TrashAssistantFixture.trash)]'
isolated TrashAssistantHandoff.swift 'let base = TrashAssistantFixture.root'
if grep -qF 'notice.orderFrontRegardless()' "$fixture/src/TrashAssistant.swift" ||
   grep -q '^@main$' "$fixture/src/Main.swift" ||
   grep -A1 -F 'let base = TrashAssistantFixture.root' "$fixture/src/TrashAssistantHandoff.swift" | grep -qF resolvingSymlinksInPath; then
    print -u2 "Fixture isolation left production entry points in place"
    exit 1
fi
cat tools/trash-assistant-recovery-test.swift >> "$fixture/src/TrashAssistant.swift"

xcrun --sdk macosx clang -isysroot "$sdk" -Wno-deprecated-declarations \
    -c "$source_dir/Native/StartupLoginBridge.c" -o "$fixture/bridge.o"
xcrun --sdk macosx swiftc -sdk "$sdk" -parse-as-library -whole-module-optimization -framework CoreServices \
    -I "$source_dir/Native" "$fixture"/src/*.swift "$fixture/bridge.o" -o "$parent/Contents/MacOS/Fixture"
cp "$parent/Contents/MacOS/Fixture" "$assistant/Contents/MacOS/Fixture"
for app in "$parent" "$assistant"; do
    if [[ "$app" == "$assistant" ]]; then
        identifier="$assistant_id"
        mode='<key>LSUIElement</key><true/><key>OrganizerTrashAssistant</key><true/>'
    else
        identifier="$parent_id"
        mode='<key>LSBackgroundOnly</key><true/>'
    fi
    cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>Fixture</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    $mode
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
"$assistant/Contents/MacOS/Fixture" --verify-recovery > "$fixture/assistant.log" 2>&1 &
assistant_pid=$!
wait "$assistant_pid"
assistant_pid=

wait_for_marker() {
    for attempt in {1..150}; do
        [[ -s "$fixture/$1" ]] && return
        if [[ -s "$fixture/login-failure" ]]; then
            cat "$fixture/login-failure" >&2
            return 1
        fi
        sleep 0.1
    done
    print -u2 "Timed out waiting for $1"
    return 1
}

touch "$fixture/login-mode"
registered=1
"$parent/Contents/MacOS/Fixture" --register
wait_for_marker login-ready
assistant_pid_from_system=$(<"$fixture/login-ready")
kill -0 "$assistant_pid_from_system"
"$parent/Contents/MacOS/Fixture" --trash-target
wait_for_marker login-reviewed
"$parent/Contents/MacOS/Fixture" --unregister
for attempt in {1..100}; do
    if ! kill -0 "$assistant_pid_from_system" 2>/dev/null; then break; fi
    sleep 0.1
done
if kill -0 "$assistant_pid_from_system" 2>/dev/null; then
    print -u2 "Isolated helper did not stop after unregistering"
    exit 1
fi
registered=0
print "Service Management launched and stopped the isolated login helper"
cat "$fixture/login-reviewed"
print
