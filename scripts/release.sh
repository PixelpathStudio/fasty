#!/usr/bin/env bash
# Makes the file people download: build/release/Fasty-<version>.dmg, signed, checked by Apple.
#
#   scripts/release.sh           the real one; stops at the first thing that is wrong
#   scripts/release.sh --trial   the same file for a test on this Mac: any certificate, not sent to
#                                Apple, "-trial" in its name. Never publish it.
#
# Once before the first release, by the person who holds the Apple account:
#   1. Xcode, Settings, Accounts, the team, Manage Certificates, +, "Developer ID Application".
#   2. xcrun notarytool store-credentials fasty-notary --apple-id <your Apple ID> --team-id <team>
#      It asks for an app-specific password (account.apple.com) and keeps it in the Keychain.
# Nothing is published here: the draft release on GitHub is a step of its own.
set -euo pipefail
cd "$(dirname "$0")/.."

TRIAL=0; [[ "${1:-}" = --trial ]] && TRIAL=1
PROFILE="${FASTY_NOTARY_PROFILE:-fasty-notary}"
VERSION="$(cat VERSION)"
OUT=build/release
stop() { echo "release: $*" >&2; exit 1; }

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || stop "VERSION is \"$VERSION\", not like 1.0.0"
if [[ $TRIAL = 0 ]]; then
  [[ -z "$(git status --porcelain --untracked-files=no)" ]] || stop "there are changes that are not committed"
  ID="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
  [[ -n "$ID" ]] || stop "no \"Developer ID Application\" certificate in the Keychain (step 1 at the top of this file)"
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || stop "Apple's check is not set up (step 2 at the top of this file)"
  export FASTY_SIGN_IDENTITY="$ID" FASTY_TIMESTAMP=1
  NAME="Fasty-$VERSION"
else
  NAME="Fasty-$VERSION-trial"
fi

scripts/build-app.sh release
APP=build/Fasty.app

echo "==> looking at the app"
codesign --verify --deep --strict "$APP"
for a in "$APP" "$APP/Contents/Helpers/FastyFixture.app"; do
  # Read whole before looking: with pipefail, a grep that stops early makes the answer wrong.
  facts="$(codesign -d --verbose=2 "$a" 2>&1)"; rights="$(codesign -d --entitlements - "$a" 2>/dev/null)"
  [[ "$facts" = *"(runtime)"* ]] || stop "$a has no hardened runtime"
  [[ "$rights" != *get-task-allow* ]] || stop "$a can be debugged by anyone (get-task-allow)"
done
[[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" = "$VERSION" ]] || stop "the app says another version"
for f in speaker.mlmodelc/weights/weight.bin LICENSE THIRD_PARTY_NOTICES.md AppIcon.icns; do
  [[ -s "$APP/Contents/Resources/$f" ]] || stop "$f is missing in the app"
done
if LC_ALL=C grep -rqaF "/Users/$(id -un)/" "$APP"; then
  echo "note: the program holds folder paths of this Mac (/Users/$(id -un)/…)"
  [[ $TRIAL = 1 ]] || stop "a published app must not"
fi

# Sends a file to Apple and waits. On a no, Apple's own reasons are shown.
check() {
  local answer id
  answer="$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)" || true
  id="$(plutil -extract id raw - <<<"$answer" 2>/dev/null || true)"
  [[ "$(plutil -extract status raw - <<<"$answer" 2>/dev/null)" = Accepted ]] && return
  [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2
  stop "Apple did not accept $1"
}

mkdir -p "$OUT"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
if [[ $TRIAL = 0 ]]; then
  echo "==> Apple's check of the app"
  ditto -c -k --keepParent "$APP" "$STAGE/Fasty.zip"
  check "$STAGE/Fasty.zip"
  # The answer travels with the app, so it also opens with no internet.
  xcrun stapler staple "$APP"
fi

echo "==> the disk image"
mkdir "$STAGE/image"
ditto "$APP" "$STAGE/image/Fasty.app"
ln -s /Applications "$STAGE/image/Applications"
hdiutil create -quiet -volname Fasty -srcfolder "$STAGE/image" -format UDZO -ov "$OUT/$NAME.dmg"

if [[ $TRIAL = 0 ]]; then
  codesign --timestamp --sign "$ID" "$OUT/$NAME.dmg"
  echo "==> Apple's check of the disk image"
  check "$OUT/$NAME.dmg"
  xcrun stapler staple "$OUT/$NAME.dmg"
  xcrun stapler validate "$OUT/$NAME.dmg"
  xcrun stapler validate "$APP"
  # What macOS itself asks when somebody opens a download.
  spctl --assess --type open --context context:primary-signature --verbose "$OUT/$NAME.dmg"
  spctl --assess --type execute --verbose "$APP"
fi
hdiutil verify -quiet "$OUT/$NAME.dmg"
(cd "$OUT" && shasum -a 256 "$NAME.dmg" | tee "$NAME.dmg.sha256")
echo "==> $OUT/$NAME.dmg ($(du -h "$OUT/$NAME.dmg" | cut -f1 | tr -d ' '))"
