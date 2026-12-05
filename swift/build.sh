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

mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources" "$TRASH_ASSISTANT/Contents/MacOS"
slices=()
for architecture in x86_64 arm64; do
    target="${architecture}-apple-macosx${DEPLOYMENT_TARGET}"
    bridge="$BUILD_DIR/StartupLoginBridge-$architecture.o"
    executable="$BUILD_DIR/Clero-$architecture"
    xcrun --sdk macosx clang -target "$target" -isysroot "$SDK" \
        -Wno-deprecated-declarations -c "$NATIVE_DIR/StartupLoginBridge.c" -o "$bridge"
    xcrun --sdk macosx swiftc -target "$target" -sdk "$SDK" -parse-as-library -O \
        -framework CoreServices -I "$NATIVE_DIR" "$SOURCE_DIR"/Sources/*.swift "$bridge" \
        -o "$executable"
    slices+=("$executable")
done
xcrun lipo -create "${slices[@]}" -output "$STAGED_APP/Contents/MacOS/Clero"
cp "$SOURCE_DIR/Info.plist" "$STAGED_APP/Contents/"
cp "$STAGED_APP/Contents/MacOS/Clero" "$TRASH_ASSISTANT/Contents/MacOS/"
cp "$SOURCE_DIR/TrashAssistant-Info.plist" "$TRASH_ASSISTANT/Contents/Info.plist"
cp "$SOURCE_DIR/AppIcon.png" "$STAGED_APP/Contents/Resources/AppIcon.png"
# The same tile without the Dock shadow, for small sizes inside the app.
cp "$SOURCE_DIR/BrandIcon.png" "$STAGED_APP/Contents/Resources/BrandIcon.png"
# Every size macOS asks for, from the 1024-point master.
ICONSET="$BUILD_DIR/AppIcon.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size "$STAGED_APP/Contents/Resources/AppIcon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) "$STAGED_APP/Contents/Resources/AppIcon.png" \
        --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$STAGED_APP/Contents/Resources/AppIcon.icns"
# Privacy grants such as Full Disk Access are tied to the designated requirement. An ad-hoc signature's
# default requirement is the build's hash, so every rebuild silently lost the grant. Local builds therefore
# pin the requirement to the bundle identifier; set CLERO_SIGN_IDENTITY to sign with a real certificate.
SIGN_IDENTITY="${CLERO_SIGN_IDENTITY:--}"
sign_bundle() {
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        codesign --force --sign - -r="designated => identifier \"$2\"" "$1"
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
