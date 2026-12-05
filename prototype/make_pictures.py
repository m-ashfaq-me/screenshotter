"""Draws the photo-like pictures used by the rendered test pages.

    python3 make_pictures.py

They are synthetic, so they can live in a public repository, but they have
what makes a photograph hard for the visual source: grain, soft gradients,
JPEG artefacts, and flat patches with straight sides (a wall, a window, a
lake). They are not real photographs.
"""

from __future__ import annotations

import pathlib

import numpy as np
from PIL import Image, ImageFilter

OUT = pathlib.Path(__file__).resolve().parent / "pages" / "img"
W, H = 960, 600


def finish(pixels: np.ndarray, name: str, grain: float, rng: np.random.Generator) -> None:
    pixels = pixels + rng.normal(0, grain, pixels.shape)
    image = Image.fromarray(np.clip(pixels, 0, 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(0.7))
    image.save(OUT / name, quality=84)
    print(name)


def ridge(rng: np.random.Generator, base: float, height: float) -> np.ndarray:
    x = np.linspace(0, 1, W)
    y = sum(rng.uniform(0.3, 1) / k * np.sin(2 * np.pi * (k * x * rng.uniform(0.8, 1.2) + rng.uniform())) for k in range(1, 7))
    return base + height * y / np.abs(y).max()


def landscape(rng: np.random.Generator) -> np.ndarray:
    """Sky gradient, sun, three ridges, a flat lake."""
    ys, xs = np.mgrid[0:H, 0:W].astype(np.float32)
    t = (ys / H)[..., None]
    pixels = (1 - t) * np.array([92, 148, 222]) + t * np.array([246, 214, 170])
    sun = np.exp(-(((xs - 680) / 70) ** 2 + ((ys - 170) / 70) ** 2))[..., None]
    pixels = pixels + sun * np.array([120, 90, 30])
    for base, height, colour in [(330, 60, (96, 122, 150)), (390, 45, (62, 98, 92)), (450, 30, (38, 70, 52))]:
        line = ridge(rng, base, height)
        mask = (ys > line[None, :])[..., None]
        texture = rng.normal(0, 9, (H, W, 1)) + 14 * np.sin(xs / 11 + ys / 7)[..., None]
        pixels = np.where(mask, np.array(colour) + texture, pixels)
    lake = ((ys > 500) & (xs > 120) & (xs < 760))[..., None]
    return np.where(lake, np.array([120, 160, 196]) + 6 * np.sin(ys / 3)[..., None], pixels)


def interior(rng: np.random.Generator) -> np.ndarray:
    """A lit wall, a window, a picture frame and a table: flat patches with straight sides."""
    ys, xs = np.mgrid[0:H, 0:W].astype(np.float32)
    light = (1 - 0.35 * np.hypot((xs - 250) / W, (ys - 120) / H))[..., None]
    pixels = np.array([214, 204, 190]) * light
    def patch(x0, y0, x1, y1, colour, shade=0.0):
        nonlocal pixels
        mask = ((xs >= x0) & (xs < x1) & (ys >= y0) & (ys < y1))[..., None]
        pixels = np.where(mask, np.array(colour) * (1 - shade * (ys / H)[..., None]), pixels)
    patch(560, 70, 860, 330, (236, 244, 250))          # window
    patch(560, 195, 860, 203, (120, 110, 100))         # its bar
    patch(706, 70, 714, 330, (120, 110, 100))
    patch(110, 110, 330, 270, (64, 84, 110))           # picture frame
    patch(126, 126, 314, 254, (188, 150, 110), 0.3)
    patch(0, 430, W, H, (120, 86, 60), 0.25)           # table
    patch(380, 360, 470, 430, (200, 60, 50))           # a red box on the table
    return pixels


def bokeh(rng: np.random.Generator) -> np.ndarray:
    """Out-of-focus lights on a dark background: no straight sides at all."""
    ys, xs = np.mgrid[0:H, 0:W].astype(np.float32)
    pixels = np.zeros((H, W, 3), dtype=np.float32) + np.array([22, 26, 44])
    for _ in range(46):
        cx, cy, r = rng.uniform(0, W), rng.uniform(0, H), rng.uniform(24, 80)
        colour = np.array([rng.uniform(120, 255), rng.uniform(90, 220), rng.uniform(60, 200)])
        disc = np.clip((r - np.hypot(xs - cx, ys - cy)) / 6, 0, 1)[..., None]
        pixels = pixels + 0.34 * disc * colour
    return pixels


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(7)
    finish(landscape(rng), "landscape.jpg", 5, rng)
    finish(interior(rng), "interior.jpg", 3, rng)
    finish(bokeh(rng), "bokeh.jpg", 4, rng)


if __name__ == "__main__":
    main()
