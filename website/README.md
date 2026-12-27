# Fasty website

A single static page with no build step: `index.html`, `styles.css`, `main.js`, `stats.js`, plus `fonts/` and `art/`. It loads nothing from other sites.

## Preview

```bash
python3 -m http.server 8790 --bind 127.0.0.1 --directory website
```

Then open http://127.0.0.1:8790.

## Going live

The website is at `fasty.pixelpathstudio.in`, a Cloudflare Worker. The disk images are in its R2 bucket `fasty-downloads`, since a website file may not be over 25 MB there; `cloudflare/worker.js` hands them out under `/download`.

1. `scripts/release.sh` makes the disk image.
2. `python3 website/update-stats.py` refreshes the commit and star numbers. It uses the public repository when there is one, otherwise this checkout's history (`"source": "local"` in `stats.js`). The page never calls GitHub itself.
3. `scripts/site.sh` puts what goes online in `build/site`: the page and `latest.json` (Fasty asks for it once a day).
4. The disk image goes up first, then the website: from then on every Fasty tells about the new version.

```bash
V=$(cat VERSION)
wrangler r2 object put "fasty-downloads/Fasty-$V.dmg" --file "build/release/Fasty-$V.dmg" --remote
wrangler deploy -c website/cloudflare/wrangler.json --var "VERSION:$V"
```

The GitHub buttons work once `PixelpathStudio/fasty` is public.

## How it follows the brand

- Light only, on white and cool sky blues. Yellow-to-orange appears only where there is energy.
- Fasty is drawn in `main.js` from `brand/fasty.svg` and `brand/moods`. Each scene uses the mood the app would show; the body never changes. The puck, the target ring and the speaking sparks match the app.
- The clouds are our own, made by `art/clouds.py`.
- Type is Geist and Geist Mono (SIL Open Font License), served from `fonts/`.
- With Reduce Motion on, nothing plays by itself; scrolling still steps through the demo.
