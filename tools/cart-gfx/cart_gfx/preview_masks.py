"""Draw masks.json polygons over each reference and save the framed edge map.

    .venv/bin/python -m cart_gfx.preview_masks [out_dir]

Writes <out_dir>/<ref>_overlay.png and <ref>_edges.png (default: art/out/_masks).
Green = include, red = exclude, other colours = part priors.
"""
from __future__ import annotations

import sys
from pathlib import Path

import cv2
import numpy as np

from . import config
from .edges import build_edge_map, load_rgb

PART_COLOURS = {"roof": (0, 200, 255), "seats": (255, 0, 255), "wheels": (255, 160, 0), "body": (0, 120, 255)}


def preview(out: Path) -> list[Path]:
    cfg = config.load_masks_config()
    out.mkdir(parents=True, exist_ok=True)
    written = []
    sizes = {v.ref: (v.width, v.height) for v in config.VIEW_DEFAULTS.values() if v.ref}
    for key, ref_cfg in cfg.items():
        if key.startswith("_"):
            continue
        path = config.refs_dir() / ref_cfg["file"]
        rgb = load_rgb(path)
        h, w = rgb.shape[:2]
        ov = rgb.copy()

        def draw(polys, colour, thick=3):
            for p in polys or []:
                pts = np.round(np.array(p) * [w, h]).astype(np.int32)
                cv2.polylines(ov, [pts], True, colour, thick)

        draw(ref_cfg.get("include"), (0, 255, 0), 4)
        draw(ref_cfg.get("exclude"), (255, 0, 0), 4)
        for part, polys in (ref_cfg.get("parts") or {}).items():
            draw(polys, PART_COLOURS.get(part, (255, 255, 255)), 2)
        p1 = out / f"{key}_overlay.png"
        cv2.imwrite(str(p1), cv2.cvtColor(ov, cv2.COLOR_RGB2BGR))
        width, height = sizes.get(key, (832, 1040))
        em = build_edge_map(path, ref_cfg, width, height)
        p2 = out / f"{key}_edges.png"
        cv2.imwrite(str(p2), em.image)
        written += [p1, p2]
    return written


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else config.out_dir() / "_masks"
    for p in preview(target):
        print(p)
