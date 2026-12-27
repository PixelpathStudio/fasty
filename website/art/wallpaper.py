#!/usr/bin/env python3
"""Draws wallpaper.webp, the desktop picture in the demo: folds of light, our own, not Apple's."""
import os
import numpy as np
from PIL import Image
W, H = 1600, 1000
x, y = np.meshgrid(np.linspace(0, 1.6, W), np.linspace(0, 1, H))
hexc = lambda h: np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], float)
def mix(a, b, t): return a + (b - a) * t[..., None]
img = mix(hexc("2A1F5C"), hexc("7A3C8F"), np.clip(y * 1.3, 0, 1))
# Each fold: a wavy edge, lit along the crest and fading into its own shade below it.
FOLDS = [(.30, .12, 2.1, .3, "5B3A9E", "2D2268"), (.44, .15, 1.7, 1.7, "B2478F", "4B2A7C"), (.58, .13, 2.0, 3.1, "EE6F6B", "7E3585"),
         (.72, .12, 1.6, 4.4, "FBA765", "B4477C"), (.88, .10, 1.9, 5.6, "FFD59A", "E2706A")]
for base, amp, f, ph, crest, deep in FOLDS:
    edge = base + amp * np.sin(x * f + ph) + amp * .35 * np.sin(x * f * 2.3 + ph * 1.7) - .10 * (x - .8)
    d = y - edge
    cover = 1 / (1 + np.exp(-d * 260))
    img = mix(img, img * .72, np.exp(-np.clip(-d, 0, 1) * 16) * (1 - cover) * .8)
    img = mix(img, mix(hexc(crest), hexc(deep), np.clip(d / .34, 0, 1) ** .8), cover)
img += np.random.default_rng(3).normal(0, 1.2, img.shape)
Image.fromarray(np.clip(img, 0, 255).astype("uint8")).save(os.path.join(os.path.dirname(os.path.abspath(__file__)), "wallpaper.webp"), quality=82, method=6)
