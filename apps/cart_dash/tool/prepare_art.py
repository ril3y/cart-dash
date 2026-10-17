"""Builds the app's 1x cart art (WebP) from the chosen cart-gfx renders.

Run with any Python that has Pillow + numpy + OpenCV (e.g. the cart-gfx
venv):
  ../../tools/cart-gfx/.venv/bin/python tool/prepare_art.py

Chosen M0 renders (recipes in art/recipes/<stem>.json; regenerate with
cart-gfx `rerender`):
  hero  front34_base_full_s302_20261017T184227Z  (grey backdrop, 832x1040)
  side  side_base_full_s404_20261017T184846Z     (charcoal backdrop, 1216x832)

Inputs per render, all made by cart-gfx and committed next to the render:
  <stem>.png                 the render
  <stem>_cut.png             remove_background (GrabCut fallback: BiRefNet is
                             not installed on zeus yet); hero only, used as
                             the seed of a refined GrabCut here

Steps:
  1. Paint out known emblems (cv2.inpaint over small boxes found by eye).
  2. Matte. Hero: GrabCut seeded by the cut-out (probable FG), a hand-drawn
     outline (outside = background), the lower body and the roof (definite
     FG). Side: the outline. Then erode 2 px and feather (Gaussian).
  3. Composite onto the flat stage colour (#0E0F11) with a soft vignette;
     the hero keeps nothing of its grey wall (bg_keep 0), the side view
     half of its near-black studio floor under a wide feather. Glass (the hero's windshield)
     shows the wall behind it, so it is pulled most of the way to the
     stage ("tinted glass"). The side view also fades to the stage at its
     borders, so no backdrop rectangle shows in the Charging pane.
  4. Body-paint masks for recolour: white-paint pixels (bright, low
     saturation) inside hand-drawn body-panel polygons (hood/cowl, side
     boxes, rear panels; never the seats, roof or grille), cleaned up and
     cut by the matte. Hero and side.
  5. Resize to the 1x size it is shown at and save WebP (lossy art,
     lossless masks).

Outputs (assets/art/):
  hero_front34.webp       416x520  CarCard hero (card art box ~414x514)
  hero_front34_body.webp  416x520  body-paint mask (alpha = paint) for recolour
  side_xray.webp          640x438  Charging see-through side view
  side_xray_body.webp     640x438  body-paint mask for the side view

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
        "matte": "grabcut",
        # Cart outline in source pixels (outside = background for GrabCut).
        "outline": [(30, 270), (10, 400), (15, 500), (20, 560), (18, 620), (25, 690), (60, 705),
                    (100, 700), (240, 800), (245, 1040), (450, 1040), (470, 920), (560, 880),
                    (640, 920), (720, 930), (770, 880), (778, 760), (765, 600), (720, 590),
                    (700, 640), (610, 560), (605, 250), (580, 210), (300, 92), (230, 95)],
        # Roof: white on a grey wall, GrabCut alone loses parts of it.
        "fg": [[(38, 272), (55, 240), (230, 98), (290, 95), (560, 175), (582, 212),
                (575, 226), (530, 230), (300, 160), (80, 252), (45, 282)]],
        # Everything below this row inside the cut is cart (body, tyres).
        "fg_below": 560,
        # Windshield: the wall shows through it.
        "glass": [[(298, 212), (545, 238), (600, 490), (305, 500)]],
        "glass_keep": 0.3,
        "emblems": [],
        # Body-paint panels: (polygon, min brightness V, max saturation S).
        "paint": [
            # hood + front cowl (high V: keeps the grey vent out)
            ([(295, 560), (380, 532), (600, 540), (655, 575), (690, 650), (690, 690),
              (600, 715), (480, 745), (400, 740), (330, 705), (295, 640)], 125, 75),
            # side of the cowl / box under the front bench
            ([(100, 590), (250, 560), (300, 560), (300, 700), (260, 720), (235, 760),
              (150, 740), (100, 690)], 70, 75),
            # rear side panel (below the rear cushion, never the seat backs)
            ([(18, 548), (140, 548), (150, 600), (140, 650), (100, 665), (60, 640),
              (18, 610)], 70, 75),
        ],
        "edge_fade": 0,
        "bg_keep": 0.0,
        "feather": 1.6,
    },
    "side": {
        "dir": "art/out/side/base",
        "stem": "side_base_full_s404_20261017T184846Z",
        "size": (640, 438),
        "out": "side_xray.webp",
        "mask_out": "side_xray_body.webp",
        # Charcoal render: GrabCut struggles with black tyres on a dark floor,
        # so only the outline drives the matte here.
        "matte": "outline",
        "outline": [(330, 60), (1065, 75), (1065, 105), (1030, 120), (1035, 260), (1110, 330),
                    (1125, 425), (1040, 450), (1030, 600), (960, 620), (900, 590), (470, 610),
                    (420, 700), (380, 770), (300, 785), (220, 760), (190, 700), (155, 620),
                    (160, 520), (175, 455), (225, 395), (300, 330), (300, 140)],
        # Small rectangular wordmark badge on the cowl.
        "emblems": [(222, 416, 254, 454)],
        "paint": [
            ([(160, 450), (200, 395), (290, 368), (370, 372), (420, 420), (445, 520),
              (450, 560), (400, 545), (330, 560), (250, 540), (200, 520), (170, 500)], 50, 45),
            ([(400, 480), (435, 470), (450, 555), (420, 560)], 50, 45),
            ([(495, 445), (700, 440), (700, 560), (500, 545)], 50, 45),
            ([(705, 415), (1000, 400), (1030, 420), (985, 470), (940, 500), (710, 525)], 50, 45),
        ],
        # Fade to the stage over this many output pixels at the borders.
        "edge_fade": 36,
        # The studio backdrop is already near the stage colour: keep some of
        # it (floor shadow, gaps between seats) under a wide feather, so the
        # outline polygon never shows as an edge.
        "bg_keep": 0.5,
        "feather": 7.0,
    },
}


def poly_mask(size, polys):
    m = Image.new("L", size, 0)
    d = ImageDraw.Draw(m)
    for pts in polys:
        d.polygon(pts, fill=255)
    return np.asarray(m) > 0


def outline_mask(size, pts):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).polygon(pts, fill=255)
    return np.asarray(m)


def matte(spec, rgb, d, stem):
    """Foreground alpha 0..1 (float32, HxW)."""
    h, w = rgb.shape[:2]
    outline = outline_mask((w, h), spec["outline"]) > 0
    if spec["matte"] == "grabcut":
        cut = np.array(Image.open(d / f"{stem}_cut.png").convert("RGBA"))[..., 3] > 128
        m = np.full((h, w), cv2.GC_BGD, np.uint8)
        m[outline] = cv2.GC_PR_BGD
        m[outline & cut] = cv2.GC_PR_FGD
        core = cv2.erode((outline & cut).astype(np.uint8), np.ones((25, 25), np.uint8)) > 0
        m[core & (np.arange(h)[:, None] > spec["fg_below"])] = cv2.GC_FGD
        m[poly_mask((w, h), spec["fg"]) & outline] = cv2.GC_FGD
        bgd = np.zeros((1, 65), np.float64)
        fgd = np.zeros((1, 65), np.float64)
        cv2.grabCut(cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR), m, None, bgd, fgd, 6,
                    cv2.GC_INIT_WITH_MASK)
        fg = ((m == cv2.GC_FGD) | (m == cv2.GC_PR_FGD)).astype(np.uint8) * 255
        # Drop specks; keep the cart.
        fg = cv2.morphologyEx(fg, cv2.MORPH_OPEN, np.ones((5, 5), np.uint8))
    else:
        fg = outline.astype(np.uint8) * 255
    fg = cv2.erode(fg, np.ones((5, 5), np.uint8))  # ~2 px in from the edge
    return cv2.GaussianBlur(fg, (0, 0), spec["feather"]).astype(np.float32) / 255.0


def vignette(h, w):
    """Stage colour, a touch lighter behind the cart (studio pool of light)."""
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    r = np.hypot((xx - w * 0.5) / (w * 0.62), (yy - h * 0.55) / (h * 0.62))
    k = np.clip(1 - r, 0, 1) ** 1.6
    lift = np.array([0x08, 0x09, 0x0A], np.float32)
    return STAGE + lift * k[..., None]


def paint_mask(spec, rgb, fg):
    h, w = rgb.shape[:2]
    hsv = cv2.cvtColor(rgb, cv2.COLOR_RGB2HSV)
    out = np.zeros((h, w), bool)
    for pts, vmin, smax in spec["paint"]:
        reg = poly_mask((w, h), [pts])
        out |= reg & (hsv[..., 2] >= vmin) & (hsv[..., 1] <= smax)
    m = out.astype(np.uint8) * 255
    m = cv2.morphologyEx(m, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    m = cv2.morphologyEx(m, cv2.MORPH_CLOSE, np.ones((11, 11), np.uint8))
    return (m.astype(np.float32) * fg).astype(np.uint8)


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

    fg = matte(spec, rgb, d, stem)
    stage = vignette(h, w)
    src = rgb.astype(np.float32)
    if spec.get("glass"):
        g = poly_mask((w, h), spec["glass"]).astype(np.uint8) * 255
        g = cv2.GaussianBlur(g, (0, 0), 3).astype(np.float32)[..., None] / 255.0
        k = spec["glass_keep"]
        src = src * (1 - g) + (src * k + stage * (1 - k)) * g
    a = fg[..., None]
    k = spec["bg_keep"]
    bg = rgb.astype(np.float32) * k + stage * (1 - k)
    out = src * a + bg * (1 - a)
    img = Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), "RGB")
    img = img.resize(spec["size"], Image.LANCZOS)
    fade = spec.get("edge_fade", 0)
    if fade:
        ow, oh = spec["size"]
        yy, xx = np.mgrid[0:oh, 0:ow].astype(np.float32)
        edge = np.minimum.reduce([xx, yy, ow - 1 - xx, oh - 1 - yy])
        t = np.clip(edge / fade, 0, 1)[..., None]
        t = t * t * (3 - 2 * t)
        o = np.asarray(img).astype(np.float32) * t + STAGE * (1 - t)
        img = Image.fromarray(np.clip(o, 0, 255).astype(np.uint8), "RGB")
    img.save(OUT / spec["out"], "WEBP", quality=82, method=6)

    if spec["mask_out"]:
        body = paint_mask(spec, rgb, fg)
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
