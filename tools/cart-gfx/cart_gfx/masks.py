"""Part masks for runtime recolouring (v1: colour/brightness rules + region priors).

How it works
  1. Foreground: the alpha of the image's cut-out (<stem>_cut.png from
     remove_background) if present, else a GrabCut cut-out seeded from the
     reference outline, or (fg_source="border") pixels that differ from the
     backdrop colour estimated from the image border.
  2. Region priors: the reference's part polygons from art/refs/masks.json,
     pushed through the same framing the edge map used, then dilated. The
     ControlNet keeps the render's silhouette close to the reference, so the
     priors land roughly on the right parts. Views without priors (top) fall
     back to horizontal bands of the foreground bounding box.
  3. Colour rules inside each prior:
       body   = bright, low-saturation (white paint) minus roof/seat/wheel priors
       roof   = bright, low-saturation inside the roof prior
       seats  = all foreground inside the seat prior (stripes are both black and white)
       wheels = dark AND textured (knobby tread) pixels inside the wheel priors
  4. Morphology (open, close, drop small specks), optional feather.

Limits (v1): priors are tied to the reference framing, so a render whose pose
drifted (high seed variance, low ControlNet strength, rear34/top) gets loose
masks; white seat stripes inside the body prior can leak into "body"; black
trim and the windshield frame are not separated from "wheels" when they fall
inside a wheel prior; shadows on white paint below the value threshold are
dropped. Tune with the thresholds argument and check the overlay PNG.
"""
from __future__ import annotations

from dataclasses import asdict, dataclass
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

from . import config
from .edges import compute_framing, load_rgb, polygon_mask, polys_to_canvas

DEFAULT_BG_THRESHOLD = 28.0


@dataclass
class MaskParams:
    bg_threshold: float = DEFAULT_BG_THRESHOLD  # RGB distance from the backdrop colour
    white_v: int = 150                          # HSV value >= this counts as white paint
    white_s: int = 60                           # HSV saturation <= this counts as white paint
    dark_v: int = 110                           # HSV value <= this counts as tyre/black
    tread_std: float = 12.0                     # local std of V >= this = knobby tread texture
    prior_dilate: float = 0.02                  # prior dilation, fraction of image diagonal
    open_px: int = 3
    close_px: int = 9
    min_area: float = 0.0005                    # drop components smaller than this fraction
    feather_px: int = 0                         # Gaussian feather of the final mask

    @classmethod
    def from_dict(cls, d: dict | None) -> "MaskParams":
        p = cls()
        for k, v in (d or {}).items():
            if not hasattr(p, k):
                raise ValueError(f"unknown mask threshold {k!r}; known: {list(asdict(p))}")
            setattr(p, k, type(getattr(p, k))(v))
        return p


def border_colour(rgb: np.ndarray, frac: float = 0.03) -> np.ndarray:
    h, w = rgb.shape[:2]
    b = max(2, int(min(h, w) * frac))
    ring = np.concatenate([rgb[:b].reshape(-1, 3), rgb[-b:].reshape(-1, 3),
                           rgb[:, :b].reshape(-1, 3), rgb[:, -b:].reshape(-1, 3)])
    return np.median(ring, axis=0)


def fill_holes(mask: np.ndarray) -> np.ndarray:
    h, w = mask.shape
    flood = mask.copy()
    ff = np.zeros((h + 2, w + 2), np.uint8)
    # Seed from every border background pixel so we do not depend on (0, 0).
    border = [(x, 0) for x in range(0, w, 8)] + [(x, h - 1) for x in range(0, w, 8)] + \
             [(0, y) for y in range(0, h, 8)] + [(w - 1, y) for y in range(0, h, 8)]
    for x, y in border:
        if flood[y, x] == 0:
            cv2.floodFill(flood, ff, (x, y), 128)
    return np.where(flood == 128, 0, 255).astype(np.uint8)


def clean(mask: np.ndarray, p: MaskParams) -> np.ndarray:
    m = mask
    if p.open_px > 1:
        m = cv2.morphologyEx(m, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (p.open_px,) * 2))
    if p.close_px > 1:
        m = cv2.morphologyEx(m, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (p.close_px,) * 2))
    n, labels, stats, _ = cv2.connectedComponentsWithStats(m, connectivity=8)
    min_px = p.min_area * m.size
    out = np.zeros_like(m)
    for k in range(1, n):
        if stats[k, cv2.CC_STAT_AREA] >= min_px:
            out[labels == k] = 255
    return out


def foreground(rgb: np.ndarray, p: MaskParams, fill: bool = True) -> np.ndarray:
    bg = border_colour(rgb).astype(np.float32)
    dist = np.linalg.norm(rgb.astype(np.float32) - bg, axis=2)
    fg = np.where(dist > p.bg_threshold, 255, 0).astype(np.uint8)
    fg = clean(fg, p)
    return fill_holes(fg) if fill else fg


def infer_view(image: Path) -> str | None:
    parts = image.resolve().parts
    for v in config.VIEWS:
        if v in parts:
            return v
    stem = image.stem
    for v in config.VIEWS:
        if stem.startswith(v + "_"):
            return v
    return None


def part_priors(view: str | None, shape_hw: tuple[int, int], masks_cfg: dict | None = None) -> dict[str, np.ndarray]:
    """Rasterised part priors in image space for a view (empty dict if none)."""
    if not view or view not in config.VIEW_DEFAULTS:
        return {}
    vd = config.VIEW_DEFAULTS[view]
    if not vd.ref:
        return {}
    cfg = (masks_cfg or config.load_masks_config()).get(vd.ref)
    if not cfg or not cfg.get("parts"):
        return {}
    ref_path = config.refs_dir() / cfg["file"]
    with Image.open(ref_path) as im:
        rw, rh = im.size
    fr = compute_framing(rw, rh, vd.width, vd.height, cfg)
    out = {}
    for part, polys in cfg["parts"].items():
        canvas_polys = polys_to_canvas(polys, rw, rh, fr)
        out[part] = polygon_mask(shape_hw, canvas_polys)
    return out


def _band(fg: np.ndarray, y0: float, y1: float) -> np.ndarray:
    ys, xs = np.nonzero(fg)
    m = np.zeros_like(fg)
    if ys.size == 0:
        return m
    top, bot = ys.min(), ys.max()
    a, b = int(top + (bot - top) * y0), int(top + (bot - top) * y1)
    m[a:b + 1] = 255
    return m


FALLBACK_BANDS = {"roof": (0.0, 0.22), "seats": (0.25, 0.6), "body": (0.35, 0.85), "wheels": (0.65, 1.0)}


def compute_part_mask(rgb: np.ndarray, part: str, view: str | None, p: MaskParams,
                      masks_cfg: dict | None = None, fg: np.ndarray | None = None) -> tuple[np.ndarray, dict]:
    """fg: optional foreground mask (e.g. a cut-out's alpha); default = border-colour estimate."""
    if part not in config.PARTS:
        raise ValueError(f"part must be one of {config.PARTS}, got {part!r}")
    h, w = rgb.shape[:2]
    if fg is None:
        fg = foreground(rgb, p)
    else:
        fg = np.where(fg > 127, 255, 0).astype(np.uint8)
    priors = part_priors(view, (h, w), masks_cfg)
    dil = max(1, int(p.prior_dilate * float(np.hypot(h, w))))
    kern = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * dil + 1,) * 2)
    used_priors = bool(priors.get(part) is not None)
    if used_priors:
        region = cv2.dilate(priors[part], kern)
    else:
        region = _band(fg, *FALLBACK_BANDS[part])

    hsv = cv2.cvtColor(rgb, cv2.COLOR_RGB2HSV)
    s, v = hsv[..., 1], hsv[..., 2]
    white = ((v >= p.white_v) & (s <= p.white_s)).astype(np.uint8) * 255
    dark = (v <= p.dark_v).astype(np.uint8) * 255

    if part in ("body", "roof"):
        m = white & fg & region
        if part == "body":
            for other in ("roof", "seats", "wheels"):
                if other in priors:
                    m[priors[other] > 0] = 0
    elif part == "seats":
        # Everything in the seat prior except pixels that look like the backdrop.
        bgc = border_colour(rgb).astype(np.float32)
        not_bg = (np.linalg.norm(rgb.astype(np.float32) - bgc, axis=2) > p.bg_threshold).astype(np.uint8) * 255
        m = fg & region & not_bg
    else:  # wheels: dark AND textured (tread), so smooth dark floor/shadow is dropped
        vf = v.astype(np.float32)
        mu = cv2.blur(vf, (9, 9))
        std = np.sqrt(np.maximum(cv2.blur(vf * vf, (9, 9)) - mu * mu, 0))
        tread = (std >= p.tread_std).astype(np.uint8) * 255
        m = dark & tread & fg & region
        big = MaskParams(**{**asdict(p), "close_px": max(p.close_px, 15)})
        m = clean(m, big)
    m = clean(m, p)
    if p.feather_px > 0:
        k = p.feather_px * 2 + 1
        m = cv2.GaussianBlur(m, (k, k), 0)
    info = {"view": view, "priors": "masks.json" if used_priors else "fallback bands",
            "coverage": round(float((m > 127).mean()), 4),
            "foreground_coverage": round(float((fg > 0).mean()), 4)}
    return m, info


def mask_dir_for(image: Path) -> Path:
    return image.parent / "masks"


def foreground_for(image: Path, rgb: np.ndarray, view: str | None, source: str, p: MaskParams):
    """Foreground for make_mask.

    source: auto  = alpha of <stem>_cut.png if remove_background already ran, else a
                    GrabCut cut-out seeded from the reference (robust on textured backdrops)
            cut   = require <stem>_cut.png
            border = border-colour distance only (fast, needs a plain backdrop)
    """
    if source not in ("auto", "cut", "border"):
        raise ValueError("fg_source must be auto, cut or border")
    if source == "border":
        return None, "border colour"
    cut = image.with_name(f"{image.stem}_cut.png")
    if cut.is_file():
        with Image.open(cut) as im:
            if im.mode == "RGBA" and im.size == (rgb.shape[1], rgb.shape[0]):
                return np.array(im.getchannel("A")), f"alpha of {cut.name}"
    if source == "cut":
        raise FileNotFoundError(f"{cut} not found; run remove_background first")
    from .bg import grabcut_alpha  # local import: bg depends on this module
    alpha, _ = grabcut_alpha(rgb, view, bg_threshold=p.bg_threshold)
    return alpha, "grabcut"


def make_mask(image: Path, part: str, view: str | None = None, thresholds: dict | None = None,
              out_dir: Path | None = None, fg_source: str = "auto") -> dict:
    image = Path(image)
    rgb = load_rgb(image)
    view = view or infer_view(image)
    p = MaskParams.from_dict(thresholds)
    fg, fg_desc = foreground_for(image, rgb, view, fg_source, p)
    m, info = compute_part_mask(rgb, part, view, p, fg=fg)
    info["foreground_source"] = fg_desc
    d = out_dir or mask_dir_for(image)
    d.mkdir(parents=True, exist_ok=True)
    mask_path = d / f"{image.stem}_{part}.png"
    Image.fromarray(m, "L").save(mask_path)
    # Overlay for a quick visual check: part tinted orange.
    ov = rgb.copy().astype(np.float32)
    sel = m > 127
    ov[sel] = ov[sel] * 0.45 + np.array([255, 120, 0], np.float32) * 0.55
    overlay_path = d / f"{image.stem}_{part}_overlay.jpg"
    Image.fromarray(ov.astype(np.uint8)).save(overlay_path, quality=85)
    return {"mask": str(mask_path), "overlay": str(overlay_path), "part": part,
            "thresholds": asdict(p), **info}
