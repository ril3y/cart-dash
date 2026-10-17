"""Reference photo -> masked, framed Canny edge map for the union ControlNet.

Polygons in art/refs/masks.json are normalised (0..1) to the reference photo.
`include` polygons keep edges (the cart); `exclude` polygons drop edges
(logos, UI chrome, clutter) even inside an include polygon.

Framing maps the reference onto the render canvas:
  * "full": scale to cover the canvas and centre-crop (what the proven
    front34 recipe did via ImageScale crop=center).
  * "bbox": crop to the include-polygon bounding box plus a margin, then
    scale to fit inside the canvas and letterbox with black (no edges).
The same Framing transform maps part priors into render coordinates.
"""
from __future__ import annotations

import hashlib
from dataclasses import asdict, dataclass
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

Polygon = list[list[float]]


@dataclass(frozen=True)
class Framing:
    """Affine map ref-pixel -> canvas-pixel: canvas = (ref - crop0) * scale + offset."""

    crop_x: float
    crop_y: float
    scale: float
    offset_x: float
    offset_y: float
    width: int
    height: int

    def to_canvas(self, pts_px: np.ndarray) -> np.ndarray:
        out = (pts_px - np.array([self.crop_x, self.crop_y])) * self.scale
        return out + np.array([self.offset_x, self.offset_y])

    def as_dict(self) -> dict:
        return asdict(self)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_rgb(path: Path) -> np.ndarray:
    """Load any image as RGB uint8 (alpha composited on black)."""
    im = Image.open(path)
    if im.mode in ("RGBA", "LA", "P"):
        im = im.convert("RGBA")
        bg = Image.new("RGBA", im.size, (0, 0, 0, 255))
        im = Image.alpha_composite(bg, im)
    return np.array(im.convert("RGB"))


def polygon_mask(shape_hw: tuple[int, int], polys_norm: list[Polygon]) -> np.ndarray:
    """Rasterise normalised polygons into a uint8 0/255 mask of shape (h, w)."""
    h, w = shape_hw
    m = np.zeros((h, w), np.uint8)
    for poly in polys_norm:
        if len(poly) < 3:
            raise ValueError(f"polygon needs >= 3 points, got {len(poly)}")
        pts = np.round(np.array(poly, np.float64) * [w, h]).astype(np.int32)
        cv2.fillPoly(m, [pts], 255)
    return m


def keep_mask(shape_hw: tuple[int, int], ref_cfg: dict) -> np.ndarray:
    include = ref_cfg.get("include") or [[[0, 0], [1, 0], [1, 1], [0, 1]]]
    m = polygon_mask(shape_hw, include)
    exclude = ref_cfg.get("exclude") or []
    if exclude:
        m[polygon_mask(shape_hw, exclude) > 0] = 0
    return m


def compute_framing(ref_w: int, ref_h: int, width: int, height: int, ref_cfg: dict) -> Framing:
    mode = ref_cfg.get("framing", "full")
    if mode == "full":
        scale = max(width / ref_w, height / ref_h)
        crop_w, crop_h = width / scale, height / scale
        return Framing((ref_w - crop_w) / 2, (ref_h - crop_h) / 2, scale, 0.0, 0.0, width, height)
    if mode == "bbox":
        include = ref_cfg.get("include") or [[[0, 0], [1, 0], [1, 1], [0, 1]]]
        pts = np.concatenate([np.array(p, np.float64) for p in include]) * [ref_w, ref_h]
        x0, y0 = pts.min(axis=0)
        x1, y1 = pts.max(axis=0)
        margin = float(ref_cfg.get("margin", 0.04))
        mx, my = (x1 - x0) * margin, (y1 - y0) * margin
        x0, y0 = max(0.0, x0 - mx), max(0.0, y0 - my)
        x1, y1 = min(float(ref_w), x1 + mx), min(float(ref_h), y1 + my)
        scale = min(width / (x1 - x0), height / (y1 - y0))
        off_x = (width - (x1 - x0) * scale) / 2
        off_y = (height - (y1 - y0) * scale) / 2
        return Framing(x0, y0, scale, off_x, off_y, width, height)
    raise ValueError(f"unknown framing {mode!r} (use 'full' or 'bbox')")


def warp_to_canvas(img: np.ndarray, fr: Framing, interp: int = cv2.INTER_AREA) -> np.ndarray:
    M = np.array([[fr.scale, 0, fr.offset_x - fr.crop_x * fr.scale],
                  [0, fr.scale, fr.offset_y - fr.crop_y * fr.scale]], np.float64)
    return cv2.warpAffine(img, M, (fr.width, fr.height), flags=interp,
                          borderMode=cv2.BORDER_CONSTANT, borderValue=0)


def polys_to_canvas(polys_norm: list[Polygon], ref_w: int, ref_h: int, fr: Framing) -> list[Polygon]:
    """Map ref-normalised polygons to canvas-normalised polygons."""
    out = []
    for poly in polys_norm:
        px = np.array(poly, np.float64) * [ref_w, ref_h]
        c = fr.to_canvas(px) / [fr.width, fr.height]
        out.append(c.tolist())
    return out


@dataclass
class EdgeMap:
    image: np.ndarray          # uint8 (H, W), 0/255 edges on black
    framing: Framing
    ref_sha256: str
    params: dict               # everything needed to rebuild it

    def png_bytes(self) -> bytes:
        ok, buf = cv2.imencode(".png", self.image)
        if not ok:
            raise RuntimeError("PNG encode failed")
        return buf.tobytes()


def build_edge_map(ref_path: Path, ref_cfg: dict, width: int, height: int) -> EdgeMap:
    """Canny on the full-resolution reference, mask, then frame onto the canvas."""
    rgb = load_rgb(ref_path)
    h, w = rgb.shape[:2]
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    blur = int(ref_cfg.get("blur", 3))
    if blur > 1:
        blur |= 1
        gray = cv2.GaussianBlur(gray, (blur, blur), 0)
    lo, hi = ref_cfg.get("canny", [100, 200])
    edges = cv2.Canny(gray, int(lo), int(hi))
    edges[keep_mask((h, w), ref_cfg) == 0] = 0
    fr = compute_framing(w, h, width, height, ref_cfg)
    framed = warp_to_canvas(edges, fr, cv2.INTER_AREA)
    # Re-binarise after resampling so thin lines survive downscaling.
    framed = np.where(framed > 40, 255, 0).astype(np.uint8)
    params = {
        "ref_file": ref_path.name,
        "canny": [int(lo), int(hi)],
        "blur": blur,
        "include": ref_cfg.get("include"),
        "exclude": ref_cfg.get("exclude") or [],
        "framing": ref_cfg.get("framing", "full"),
        "margin": ref_cfg.get("margin", 0.04),
        "width": width,
        "height": height,
    }
    return EdgeMap(framed, fr, sha256_file(ref_path), params)


def ref_config_from_params(params: dict) -> dict:
    """Inverse of EdgeMap.params, used by rerender to rebuild the exact edge map."""
    return {k: params[k] for k in ("canny", "blur", "include", "exclude", "framing", "margin") if k in params}
