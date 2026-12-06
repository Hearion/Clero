#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE_DIR=swift/Clero
NATIVE_DIR="$SOURCE_DIR/Native"
DEPLOYMENT_TARGET=$(plutil -extract LSMinimumSystemVersion raw "$SOURCE_DIR/Info.plist")
SDK=$(xcrun --sdk macosx --show-sdk-path)
OUTPUT_DIR="$PWD/build"
APP="$OUTPUT_DIR/Clero.app"

mkdir -p "$OUTPUT_DIR"
BUILD_DIR=$(mktemp -d "$OUTPUT_DIR/.swift-build.XXXXXX")
STAGED_APP="$BUILD_DIR/Clero.app"
TRASH_ASSISTANT="$STAGED_APP/Contents/Library/LoginItems/CleroTrashAssistant.app"
PREVIOUS_APP="$BUILD_DIR/previous.app"
AGENT_NAME=local.clero.maintenance
AGENT_EXECUTABLE="$STAGED_APP/Contents/Library/LaunchServices/$AGENT_NAME"
AGENT_SEAL="$BUILD_DIR/MaintenanceAgentBuildSeal.swift"
SIGN_IDENTITY="${CLERO_SIGN_IDENTITY:--}"

cleanup() {
    if [[ -e "$PREVIOUS_APP" && ! -e "$APP" ]]; then
        if ! mv "$PREVIOUS_APP" "$APP"; then
            printf 'Previous build preserved at %s\n' "$PREVIOUS_APP" >&2
            return
        fi
    fi
    find "$BUILD_DIR" -depth -delete
}
trap cleanup EXIT

mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources" \
    "$STAGED_APP/Contents/Library/LaunchServices" "$TRASH_ASSISTANT/Contents/MacOS"
# Both architectures build at the same time, each as one whole module with its back end on several threads:
# the release build of the app took over four minutes when the slices compiled one after the other per file.
SWIFT_THREADS=$(( $(sysctl -n hw.ncpu) > 8 ? 8 : $(sysctl -n hw.ncpu) ))
wait_all() {
    local failed=0 pid
    for pid in "$@"; do wait "$pid" || failed=1; done
    return $failed
}
agent_slices=()
pids=()
for architecture in x86_64 arm64; do
    executable="$BUILD_DIR/CleroMaintenanceAgent-$architecture"
    xcrun --sdk macosx swiftc -target "${architecture}-apple-macosx${DEPLOYMENT_TARGET}" -sdk "$SDK" -O \
        -wmo -num-threads "$SWIFT_THREADS" \
        "$SOURCE_DIR/MaintenanceAgent/main.swift" "$SOURCE_DIR/Sources/MaintenanceAgentProtocol.swift" \
        "$SOURCE_DIR/Sources/ProcessCommand.swift" \
        -o "$executable" &
    pids+=($!)
    agent_slices+=("$executable")
done
wait_all "${pids[@]}"
xcrun lipo -create "${agent_slices[@]}" -output "$AGENT_EXECUTABLE"
# The helper needs its own Full Disk Access grant to work on other developers' apps. As with the bundles
# below, an ad-hoc signature would lose that grant on every rebuild unless the requirement is pinned; the
# installed copy lives in a root-owned folder, so only an administrator can put another binary at that path.
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --options runtime --identifier "$AGENT_NAME" \
        -r="designated => identifier \"$AGENT_NAME\"" "$AGENT_EXECUTABLE"
else
    codesign --force --sign "$SIGN_IDENTITY" --options runtime --identifier "$AGENT_NAME" "$AGENT_EXECUTABLE"
fi
codesign --verify --strict --all-architectures "$AGENT_EXECUTABLE"
agent_hash=$(shasum -a 256 "$AGENT_EXECUTABLE" | awk '{print $1}')
agent_intel=$(codesign -d --arch x86_64 --verbose=4 "$AGENT_EXECUTABLE" 2>&1 | awk -F= '/^CDHash=/{print $2}')
agent_arm=$(codesign -d --arch arm64 --verbose=4 "$AGENT_EXECUTABLE" 2>&1 | awk -F= '/^CDHash=/{print $2}')
[[ ${#agent_hash} -eq 64 && ${#agent_intel} -eq 40 && ${#agent_arm} -eq 40 ]]
cat > "$AGENT_SEAL" <<EOF
enum MaintenanceAgentBuildSeal {
    static let sha256 = "$agent_hash"
    static let cdhashes = ["$agent_intel", "$agent_arm"]
}
EOF

build_slice() {
    local architecture=$1
    local target="${architecture}-apple-macosx${DEPLOYMENT_TARGET}"
    local bridge="$BUILD_DIR/StartupLoginBridge-$architecture.o"
    xcrun --sdk macosx clang -target "$target" -isysroot "$SDK" \
        -Wno-deprecated-declarations -c "$NATIVE_DIR/StartupLoginBridge.c" -o "$bridge"
    xcrun --sdk macosx swiftc -target "$target" -sdk "$SDK" -parse-as-library -O -wmo -num-threads "$SWIFT_THREADS" \
        -D CLERO_PACKAGED_AGENT -framework CoreServices -I "$NATIVE_DIR" "$SOURCE_DIR"/Sources/*.swift "$bridge" \
        "$AGENT_SEAL" -o "$BUILD_DIR/Clero-$architecture"
}
slices=()
pids=()
for architecture in x86_64 arm64; do
    build_slice "$architecture" &
    pids+=($!)
    slices+=("$BUILD_DIR/Clero-$architecture")
done
wait_all "${pids[@]}"
xcrun lipo -create "${slices[@]}" -output "$STAGED_APP/Contents/MacOS/Clero"
cp "$SOURCE_DIR/Info.plist" "$STAGED_APP/Contents/"
cp "$STAGED_APP/Contents/MacOS/Clero" "$TRASH_ASSISTANT/Contents/MacOS/"
cp "$SOURCE_DIR/TrashAssistant-Info.plist" "$TRASH_ASSISTANT/Contents/Info.plist"
cp "$SOURCE_DIR/AppIcon.png" "$STAGED_APP/Contents/Resources/AppIcon.png"
# The same tile without the Dock shadow, for small sizes inside the app.
cp "$SOURCE_DIR/BrandIcon.png" "$STAGED_APP/Contents/Resources/BrandIcon.png"
# Every size macOS asks for, from a 1024-point master.
make_icns() {
    local iconset="$BUILD_DIR/$(basename "$2" .icns).iconset"
    mkdir "$iconset"
    for size in 16 32 128 256 512; do
        sips -z $size $size "$1" --out "$iconset/icon_${size}x${size}.png" >/dev/null
        sips -z $((size * 2)) $((size * 2)) "$1" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$iconset" -o "$2"
}
make_icns "$STAGED_APP/Contents/Resources/AppIcon.png" "$STAGED_APP/Contents/Resources/AppIcon.icns"
# The trash assistant shows up on its own in System Settings, so it gets the tile with a trash badge.
mkdir -p "$TRASH_ASSISTANT/Contents/Resources"
make_icns "$SOURCE_DIR/AssistantIcon.png" "$TRASH_ASSISTANT/Contents/Resources/AssistantIcon.icns"
# Privacy grants such as Full Disk Access are tied to the designated requirement. An ad-hoc signature's
# default requirement is the build's hash, so every rebuild silently lost the grant. Local builds therefore
# pin the requirement to the bundle identifier; set CLERO_SIGN_IDENTITY to sign with a real certificate.
# Caveat: an identifier is not an identity. Any local process that signs itself ad hoc with the same bundle
# identifier satisfies this requirement and inherits Clero's grants, Full Disk Access included. That is a
# trade-off for local builds only; sign anything you distribute with a Developer ID.
sign_bundle() {
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        codesign --force --options runtime --sign - -r="designated => identifier \"$2\"" "$1"
    else
        codesign --force --options runtime --sign "$SIGN_IDENTITY" "$1"
    fi
}
sign_bundle "$TRASH_ASSISTANT" local.clero.trashassistant
sign_bundle "$STAGED_APP" local.clero
codesign --verify --strict --all-architectures "$TRASH_ASSISTANT"
codesign --verify --deep --strict --all-architectures "$STAGED_APP"

zmodload zsh/system
PUBLISH_LOCK="$OUTPUT_DIR/.swift-publish.lock"
: >> "$PUBLISH_LOCK"
zsystem flock "$PUBLISH_LOCK"
if [[ -e "$APP" ]]; then
    mv "$APP" "$PREVIOUS_APP"
fi
mv "$STAGED_APP" "$APP"
