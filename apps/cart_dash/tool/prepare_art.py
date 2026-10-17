"""Copies the chosen cart-gfx renders into the app at 1x ship sizes and
builds the PLACEHOLDER body-paint mask.

Run with the cart-gfx venv (Pillow + numpy):
  ../../tools/cart-gfx/.venv/bin/python tool/prepare_art.py

Inputs (committed in art/out/ with recipes in art/recipes/):
  hero  front34_base_full_s20261017_20261017T173848Z.png (charcoal, 832x1040)
  side  side_base_full_s20261017_20261017T174229Z.png    (grey,    1216x832)

Outputs (assets/art/):
  hero_front34.png        480x600   hero for the CarCard
  hero_front34_body.png   480x600   PLACEHOLDER mask: alpha = body paint
  side_xray.png           640x438   Charging screen side view

The mask is a heuristic (bright, unsaturated pixels inside a hand-drawn
cart outline, minus the seats, roof and lights), NOT a cart-gfx
`make_mask` output. Replace it with a real per-part mask from cart-gfx
(render_layer / make_mask) when one exists; the app only needs a PNG whose
alpha marks the paint, at the same size as the hero.
"""
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

APP = Path(__file__).resolve().parents[1]
ROOT = APP.parents[1]
OUT = APP / "assets" / "art"
HERO = ROOT / "art/out/front34/base/front34_base_full_s20261017_20261017T173848Z.png"
SIDE = ROOT / "art/out/side/base/side_base_full_s20261017_20261017T174229Z.png"
HERO_SIZE = (480, 600)
SIDE_SIZE = (640, 438)


def poly(size, pts):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).polygon([(x * size[0], y * size[1]) for x, y in pts], fill=255)
    return np.asarray(m) > 0


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    hero = Image.open(HERO).convert("RGB").resize(HERO_SIZE, Image.LANCZOS)
    hero.save(OUT / "hero_front34.png", optimize=True)
    Image.open(SIDE).convert("RGB").resize(SIDE_SIZE, Image.LANCZOS).save(
        OUT / "side_xray.png", optimize=True)

    a = np.asarray(hero).astype(np.float32) / 255.0
    mx, mn = a.max(axis=2), a.min(axis=2)
    bright = mx > 0.52
    unsat = (mx - mn) < 0.10
    # Body: lower half of the cart (cowl, side panels, seat bases).
    body = poly(HERO_SIZE, [(0.02, 0.50), (0.30, 0.50), (0.55, 0.51),
                            (0.82, 0.55), (0.82, 0.70), (0.55, 0.75),
                            (0.30, 0.76), (0.12, 0.72), (0.02, 0.62)])
    seats = poly(HERO_SIZE, [(0.06, 0.25), (0.42, 0.25), (0.42, 0.53),
                             (0.06, 0.53)])
    lamps = poly(HERO_SIZE, [(0.42, 0.62), (0.60, 0.62), (0.60, 0.72),
                             (0.42, 0.72)])
    grille = poly(HERO_SIZE, [(0.62, 0.62), (0.80, 0.60), (0.80, 0.72),
                              (0.62, 0.74)])
    m = bright & unsat & body & ~seats & ~lamps & ~grille
    img = Image.fromarray((m * 255).astype(np.uint8), "L")
    img = img.filter(ImageFilter.MaxFilter(3)).filter(ImageFilter.GaussianBlur(1.2))
    rgba = Image.new("RGBA", HERO_SIZE, (255, 255, 255, 0))
    rgba.putalpha(img)
    rgba.save(OUT / "hero_front34_body.png", optimize=True)
    print("wrote", *(p.name for p in sorted(OUT.glob("*.png"))))


if __name__ == "__main__":
    main()
