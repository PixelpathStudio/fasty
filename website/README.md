# Fasty website

A single static page: `index.html`, `styles.css`, `main.js` and `favicon.svg`. There is no build step and nothing to install.

## Preview

```bash
python3 -m http.server 8765 --bind 127.0.0.1 --directory website
```

Then open http://127.0.0.1:8765.

## Before going live

- The download and GitHub buttons lead to `PixelpathStudio/fasty`: they work once it is public and has a release.
- The page loads nothing from other sites. The text is set in Geist where it is installed, else in the system font.
- Add a 1200×630 PNG social image and an `og:image` tag.

## How it follows the brand

- Light and dark follow the system setting. The button in the header cycles System, Light and Dark, and remembers the choice.
- On dark, Fasty is white with ink eyes. The yellow-to-orange echo and speaking lines are the same in both modes.
- The speaking animation is option B: four lines around Fasty follow the voice, each a beat apart. There are no dots or meter bars. "Hear Fasty" uses the browser's own voice; the lines follow its word timing, and the page shows the line as a caption.
- With Reduce Motion on, nothing plays by itself. The demo shows a still frame and a Play button, and the speaking lines just appear and fade.
