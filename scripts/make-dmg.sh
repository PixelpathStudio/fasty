#!/usr/bin/env bash
# The disk image people download, with Fasty's own install window: the app, an arrow, Applications.
#
#   scripts/make-dmg.sh APP OUT.dmg
#
# Finder itself arranges the window, so macOS may ask once whether this terminal may control
# Finder. Places and size are those of InstallBackground (Sources/FastyUI/Gallery.swift).
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:?the app}"; TO="${2:?the disk image to write}"
WORK="$(mktemp -d)"; DISK=""
clean() { [[ -z "$DISK" ]] || hdiutil detach -quiet -force "$DISK" || true; rm -rf "$WORK"; }
trap clean EXIT
[[ ! -e /Volumes/Fasty ]] || { echo "make-dmg: a disk named Fasty is open; eject it first" >&2; exit 1; }

GALLERY="$(swift build -c release --show-bin-path)/fasty-gallery"
[[ -x "$GALLERY" ]] || swift build -c release --product fasty-gallery
"$GALLERY" --install "$WORK/art"
mkdir -p "$WORK/image/.background"
tiffutil -cathidpicheck "$WORK/art/install.png" "$WORK/art/install@2x.png" -out "$WORK/image/.background/install.tiff" 2>/dev/null
ditto "$APP" "$WORK/image/Fasty.app"
ln -s /Applications "$WORK/image/Applications"
cp "$APP/Contents/Resources/AppIcon.icns" "$WORK/image/.VolumeIcon.icns"

hdiutil create -quiet -volname Fasty -srcfolder "$WORK/image" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg"
DISK="$(hdiutil attach -readwrite -noverify -noautoopen "$WORK/rw.dmg" | awk '/Volumes/ {print $1}')"
xcrun SetFile -a C /Volumes/Fasty
osascript <<'END'
with timeout of 60 seconds
  tell application "Finder"
    tell disk "Fasty"
      open
      set w to container window
      set current view of w to icon view
      set toolbar visible of w to false
      set statusbar visible of w to false
      set bounds of w to {300, 200, 960, 648}
      set o to icon view options of w
      set arrangement of o to not arranged
      set icon size of o to 112
      set text size of o to 13
      set background picture of o to file ".background:install.tiff"
      set position of item "Fasty.app" to {175, 215}
      set position of item "Applications" to {485, 215}
      update without registering applications
      delay 2
      close
    end tell
  end tell
end timeout
END
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s /Volumes/Fasty/.DS_Store ]] && break; sleep 1; done
[[ -s /Volumes/Fasty/.DS_Store ]] || { echo "make-dmg: Finder did not keep the window's arrangement" >&2; exit 1; }
rm -rf /Volumes/Fasty/.fseventsd /Volumes/Fasty/.Trashes
sync
hdiutil detach -quiet "$DISK"; DISK=""
mkdir -p "$(dirname "$TO")"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$TO"
