#!/usr/bin/env bash
# Puts the website as it goes online in build/site, for the version in build/release.
#
#   scripts/site.sh
#
# It uploads nothing: website/README.md has the commands for that.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"; DMG="Fasty-$VERSION.dmg"; OUT=build/site
stop() { echo "site: $*" >&2; exit 1; }

[[ -z "$(git status --porcelain website)" ]] || stop "website/ has changes that are not committed"
[[ -s "build/release/$DMG" ]] || stop "no build/release/$DMG: scripts/release.sh makes it"
xcrun stapler validate -q "build/release/$DMG" || stop "$DMG has not passed Apple's check"
(cd build/release && shasum -a 256 -c "$DMG.sha256" >/dev/null) || stop "$DMG is not the file release.sh made"

rm -rf "$OUT"; mkdir -p "$OUT"
rsync -a --exclude '*.py' --exclude README.md --exclude cloudflare --exclude '.*' website/ "$OUT/"
printf '{"version":"%s"}\n' "$VERSION" > "$OUT/latest.json"
cat > "$OUT/_headers" <<'H'
/*
  X-Content-Type-Options: nosniff
  X-Frame-Options: DENY
  Strict-Transport-Security: max-age=31536000
  Referrer-Policy: strict-origin-when-cross-origin
  Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src https://api.github.com; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
/latest.json
  Cache-Control: no-cache
H
echo "==> $OUT for Fasty $VERSION ($(du -sh "$OUT" | cut -f1 | tr -d ' ')), with build/release/$DMG"
