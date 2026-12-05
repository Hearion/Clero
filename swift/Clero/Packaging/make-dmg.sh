#!/bin/zsh
# Builds the Clero disk image: a fixed-size window with the background from dmg-background.swift,
# Clero on the left and an Applications shortcut on the right.
# Usage: zsh make-dmg.sh <path/to/Clero.app> <output.dmg> <volume name>
# Finder lays out the window, so this needs a logged-in session (GitHub's macOS runners have one).
set -euo pipefail

APP=$1
OUTPUT=$2
VOLUME=$3
HERE=${0:A:h}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/clero-dmg.XXXXXX")
MOUNT=""

cleanup() {
    if [[ -n "$MOUNT" && -d "$MOUNT" ]]; then hdiutil detach "$MOUNT" -force -quiet || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$WORK/stage/.background"
ditto "$APP" "$WORK/stage/Clero.app"
ln -s /Applications "$WORK/stage/Applications"
cp "$HERE/dmg-background.tiff" "$WORK/stage/.background/background.tiff"

size=$(( $(du -sm "$WORK/stage" | cut -f1) + 24 ))
hdiutil create -quiet -srcfolder "$WORK/stage" -volname "$VOLUME" -fs HFS+ -format UDRW -size "${size}m" "$WORK/layout.dmg"
MOUNT=$(hdiutil attach -readwrite -noverify -noautoopen "$WORK/layout.dmg" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')
[[ -d "$MOUNT" ]]

# The window is 640 × 420 points of content; the bounds add the 28-point title bar.
# Positions are icon centres and must match the wells drawn by dmg-background.swift.
osascript - "${MOUNT:t}" <<'APPLESCRIPT'
on run arguments
    set volumeName to item 1 of arguments
    tell application "Finder"
        tell disk volumeName
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set bounds of container window to {200, 120, 840, 568}
            set options to icon view options of container window
            set arrangement of options to not arranged
            set icon size of options to 104
            set text size of options to 13
            set background picture of options to file ".background:background.tiff"
            set position of item "Clero.app" of container window to {176, 212}
            set position of item "Applications" of container window to {464, 212}
            update without registering applications
            delay 1
            close
        end tell
    end tell
end run
APPLESCRIPT

# Give Finder a moment to write .DS_Store before the volume goes read-only.
for _ in {1..20}; do [[ -f "$MOUNT/.DS_Store" ]] && break; sleep 0.5; done
[[ -f "$MOUNT/.DS_Store" ]] || { print -u2 "Finder did not save the window layout."; exit 1; }
chmod -Rf go-w "$MOUNT" || true
sync
hdiutil detach "$MOUNT" -quiet
MOUNT=""

rm -f "$OUTPUT"
hdiutil convert -quiet "$WORK/layout.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUTPUT"
hdiutil verify -quiet "$OUTPUT"
print "Created $OUTPUT"
