#!/bin/bash
# Build Fasty.app (and FastyFixture.app) from the Swift package and sign them (decision D2).
#
#   scripts/build-app.sh [debug|release]
#
# Signing identity: $FASTY_SIGN_IDENTITY, else the first "Apple Development" identity in the
# keychain, else ad hoc. $FASTY_TIMESTAMP=1 adds Apple's secure timestamp, which a published
# build needs (scripts/release.sh). macOS ties privacy permissions to the signature, so a stable identity
# keeps permissions across rebuilds; ad-hoc builds may need permissions granted again.
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build"
VERSION="$(cat "$ROOT/VERSION")"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"

cd "$ROOT"
echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --product Fasty
swift build -c "$CONFIG" --product FastyFixture
swift build -c "$CONFIG" --product fasty-bench
swift build -c "$CONFIG" --product fasty-gallery
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

# The app icon is drawn by the same SwiftUI code as Fasty in the app (FastyUI/Gallery.swift).
echo "==> app icon"
mkdir -p "$OUT"
rm -rf "$OUT/AppIcon.iconset"
"$BIN/fasty-gallery" --iconset "$OUT/AppIcon.iconset" >/dev/null
iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"

IDENTITY="${FASTY_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')"
fi
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="-"
  echo "warning: no signing identity found; signing ad hoc. Permissions may need to be granted again after each build."
fi
echo "==> signing with: $IDENTITY"
STAMP="--timestamp=none"
[[ "${FASTY_TIMESTAMP:-}" = 1 ]] && STAMP="--timestamp"

make_app() {
  local name="$1" exe="$2" bundle_id="$3" plist_extra="$4" entitlements="$5"
  local app="$OUT/$name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$BIN/$exe" "$app/Contents/MacOS/$name"
  # The debug table names the folders of the Mac it was built on.
  strip -S "$app/Contents/MacOS/$name" 2>/dev/null
  cp "$OUT/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
  if [[ "$name" = Fasty ]]; then
    # What a download needs beside the program: the voice model and the licences.
    ditto "$ROOT/Models/speaker.mlmodelc" "$app/Contents/Resources/speaker.mlmodelc"
    cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$app/Contents/Resources/"
  fi
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
$plist_extra
</dict>
</plist>
PLIST
  local ent="$OUT/$name.entitlements"
  printf '%s\n' "$entitlements" > "$ent"
  codesign --force --options runtime $STAMP --entitlements "$ent" --sign "$IDENTITY" "$app"
  echo "==> built $app"
}

mkdir -p "$OUT"

# For the developer tools (fasty-bench); not part of Fasty.
make_app "FastyFixture" "FastyFixture" "dev.fasty.Fixture" '' \
'<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict></dict></plist>'

make_app "Fasty" "Fasty" "dev.fasty.Fasty" '  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Fasty listens while you hold the talk key, or all the time if you choose always listening. Speech is recognised on this Mac. The sound of a request also goes to OpenAI for a second transcript, unless you turn that off.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Fasty listens to this Mac’s own sound only to tell it from your voice. It is not recorded, kept or sent.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Fasty turns what you say into instructions, on this Mac.</string>
  <key>NSAppleEventsUsageDescription</key><string>Fasty does not send Apple Events; this text is shown only if macOS asks.</string>' \
'<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.device.audio-input</key><true/>
</dict></plist>'

cp "$BIN/fasty-bench" "$OUT/fasty-bench"
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$OUT/fasty-bench" >/dev/null
echo "==> built $OUT/fasty-bench"
echo
echo "Run:   open \"$OUT/Fasty.app\""
