"""Builds the app's 1x cart art (WebP) from the chosen cart-gfx renders.

Run with the cart-gfx venv (Pillow + numpy + OpenCV):
  ../../tools/cart-gfx/.venv/bin/python tool/prepare_art.py

Chosen M0 renders (recipes in art/recipes/<stem>.json; regenerate with
cart-gfx `rerender`):
  hero  front34_base_full_s302_20261017T184227Z  (grey backdrop, 832x1040)
  side  side_base_full_s404_20261017T184846Z     (charcoal backdrop, 1216x832)

Inputs per render, all made by cart-gfx and committed next to the render:
  <stem>.png                 the render
  <stem>_cut.png             remove_background (GrabCut fallback: BiRefNet is
                             not installed on zeus yet); hero only
  masks/<stem>_body.png      make_mask(part="body")

Steps:
  1. Paint out known emblems (cv2.inpaint over small boxes found by eye;
     the text check misses round badges).
  2. "Spotlight" composite: the background is pulled most of the way to the
     card's stage colour through a feathered cart mask (cut-out alpha AND a
     hand-drawn outline). A rough cut-out then only leaves a faint halo
     instead of holes, which is why the art ships opaque, not as RGBA.
  3. Resize to the 1x size it is shown at and save WebP (lossy art,
     lossless mask).

Outputs (assets/art/):
  hero_front34.webp       416x520  CarCard hero (card art box ~414x514)
  hero_front34_body.webp  416x520  body-paint mask (alpha = paint) for recolour
  side_xray.webp          640x438  Charging see-through side view

Spec 7.3.7 lists hero ~800x450 and side 640x300. The CarCard is a portrait
box, so the hero ships at the size the card shows it. The side render is a
three-quarter side view (taller than a pure profile); 640x438 keeps its
aspect and is still >= 1x in the Charging pane.
"""
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

APP = Path(__file__).resolve().parents[1]
ROOT = APP.parents[1]
OUT = APP / "assets" / "art"
STAGE = np.array([0x0E, 0x0F, 0x11], np.float32)  # CartPalette.stage

ART = {
    "hero": {
        "dir": "art/out/front34/base",
        "stem": "front34_base_full_s302_20261017T184227Z",
        "size": (416, 520),
        "out": "hero_front34.webp",
        "mask_out": "hero_front34_body.webp",
        # Cart outline in source pixels (drops floor patches the cut keeps).
        "outline": [(30, 270), (10, 400), (15, 500), (20, 560), (18, 620), (25, 690), (60, 705),
                    (100, 700), (240, 800), (245, 1040), (450, 1040), (470, 920), (560, 880),
                    (640, 920), (720, 930), (770, 880), (778, 760), (765, 600), (720, 590),
                    (700, 640), (610, 560), (605, 250), (580, 210), (300, 92), (230, 95)],
        "emblems": [],
        "bg_keep": 0.22,
    },
    "side": {
        "dir": "art/out/side/base",
        "stem": "side_base_full_s404_20261017T184846Z",
        "size": (640, 438),
        "out": "side_xray.webp",
        "mask_out": None,  # the Charging view is desaturated, not recoloured
        # Charcoal render: GrabCut struggles with black tyres on a dark floor
        # (coverage 0.15), so only the outline drives the spotlight here.
        "use_cut": False,
        "outline": [(330, 60), (1065, 75), (1065, 105), (1030, 120), (1035, 260), (1110, 330),
                    (1125, 425), (1040, 450), (1030, 600), (960, 620), (900, 590), (470, 610),
                    (420, 700), (380, 770), (300, 785), (220, 760), (190, 700), (155, 620),
                    (160, 520), (175, 455), (225, 395), (300, 330), (300, 140)],
        # Small rectangular wordmark badge on the cowl.
        "emblems": [(222, 416, 254, 454)],
        "bg_keep": 0.55,
    },
}


def outline_mask(size, pts):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).polygon(pts, fill=255)
    return np.asarray(m)


def build(spec):
    d = ROOT / spec["dir"]
    stem = spec["stem"]
    rgb = np.array(Image.open(d / f"{stem}.png").convert("RGB"))
    h, w = rgb.shape[:2]
    if spec["emblems"]:
        hole = np.zeros((h, w), np.uint8)
        for x0, y0, x1, y1 in spec["emblems"]:
            hole[y0:y1, x0:x1] = 255
        rgb = cv2.inpaint(rgb, hole, 5, cv2.INPAINT_TELEA)

    outline = outline_mask((w, h), spec["outline"])
    fg = outline
    if spec.get("use_cut", True):
        cut = np.array(Image.open(d / f"{stem}_cut.png").convert("RGBA"))[..., 3]
        fg = np.minimum(cut, outline)
    fg = cv2.GaussianBlur(fg, (0, 0), 6).astype(np.float32)[..., None] / 255.0
    k = spec["bg_keep"]
    bg = rgb.astype(np.float32) * k + STAGE * (1 - k)
    out = rgb.astype(np.float32) * fg + bg * (1 - fg)
    img = Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), "RGB")
    img = img.resize(spec["size"], Image.LANCZOS)
    img.save(OUT / spec["out"], "WEBP", quality=82, method=6)

    if spec["mask_out"]:
        body = np.array(Image.open(d / "masks" / f"{stem}_body.png").convert("L"))
        body = np.minimum(body, outline)
        m = Image.fromarray(body, "L").resize(spec["size"], Image.LANCZOS)
        m = m.filter(ImageFilter.GaussianBlur(0.8))
        rgba = Image.new("RGBA", spec["size"], (255, 255, 255, 0))
        rgba.putalpha(m)
        rgba.save(OUT / spec["mask_out"], "WEBP", lossless=True, method=6)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for spec in ART.values():
        build(spec)
    for p in sorted(OUT.iterdir()):
        print(f"{p.name:28s} {p.stat().st_size:>8d} B")


if __name__ == "__main__":
    main()
