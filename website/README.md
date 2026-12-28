# Fasty website

A single static page with no build step: `index.html`, `styles.css`, `main.js`, `stats.js`, plus `fonts/` and `art/`. The only other site it talks to is GitHub's public API, for the live numbers.

## Preview

```bash
python3 -m http.server 8790 --bind 127.0.0.1 --directory website
```

Then open http://127.0.0.1:8790.

## Going live

The website is at `fasty.pixelpathstudio.in`, a Cloudflare Worker. The disk images are in its R2 bucket `fasty-downloads`, since a website file may not be over 25 MB there; `cloudflare/worker.js` hands them out under `/download`.

1. `scripts/release.sh` makes the disk image.
2. `python3 website/update-stats.py` refreshes the commit and star numbers. These are only the numbers shown until the live ones arrive.
3. `scripts/site.sh` puts what goes online in `build/site`: the page and `latest.json` (Fasty asks for it once a day).
4. The disk image goes up first, then the website: from then on every Fasty tells about the new version.

```bash
V=$(cat VERSION)
wrangler r2 object put "fasty-downloads/Fasty-$V.dmg" --file "build/release/Fasty-$V.dmg" --remote
wrangler deploy -c website/cloudflare/wrangler.json --var "VERSION:$V"
```

## GitHub numbers

The visitor's browser asks GitHub's public API for the stars and the newest 100 commits, at most once every five minutes. No key is involved. When GitHub does not answer (offline, or over its hourly limit), the page keeps the numbers in `stats.js`. The links do not depend on it. The line in the card and in the navbar starts at the first commit and rises by one with each.

## The demo

It is drawn, not filmed: `main.js` has a timeline (`SAY`, `SHOW`, `TYPE`, `CUR`), and `render(t)` draws any second of it. It shows only what the app does. The desktop picture is made by `art/wallpaper.py`. "Hand over the busywork" plays on the same laptop: as you scroll it slides to the lower right, always facing front, and its windows change ("The ride" in `main.js`). Both places are measured from the page, so change the layout in CSS and the landing follows. With Reduce Motion, or in a window under 600px high, each section has its own picture. The two sections never show the same example. The companies, people and numbers in both are made up. Toolbar icons are Phosphor (MIT, `art/PHOSPHOR-LICENSE.txt`).

## How it follows the brand

- Light only, on white and cool sky blues. Yellow-to-orange appears only where there is energy.
- Fasty is drawn in `main.js` from `brand/fasty.svg` and `brand/moods`. Each scene uses the mood the app would show; the body never changes. The puck, the target ring and the speaking sparks match the app.
- The clouds are our own, made by `art/clouds.py`.
- Type is Geist and Geist Mono (SIL Open Font License), served from `fonts/`.
- With Reduce Motion on, nothing plays by itself; the demo's chapters can still be opened one by one.

## Sizes and spacing

Everything outside the app pictures follows the golden ratio. `--sub` in `styles.css` (the subtext size) sets every text size (`--t-…`) and gap (`--s1` to `--s8`); line heights are 1, 1.272, 1.435 and 1.618, and two-column layouts split 1 to 1.618. For new parts, use these steps, not new numbers. On phones, titles are capped so they fit.

Shadows: things on the page use `--lift` (a tight edge and a little softness, neutral grey). No tinted glows, and nothing floating in the sky gets one.
