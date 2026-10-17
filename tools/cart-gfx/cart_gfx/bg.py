"""Background removal: ComfyUI RemoveBackground (BiRefNet) when a model is
installed, otherwise a local OpenCV GrabCut seeded from the reference mask."""
from __future__ import annotations

import io
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

from . import config
from .comfy import SAVE_NODE, ComfyClient, ComfyError, build_bg_removal_graph
from .edges import compute_framing, load_rgb, polygon_mask, polys_to_canvas, sha256_file
from .masks import DEFAULT_BG_THRESHOLD, MaskParams, foreground, infer_view


def include_prior(view: str | None, shape_hw: tuple[int, int]) -> np.ndarray | None:
    """The reference's include polygon (the cart outline) mapped into image space."""
    if not view or view not in config.VIEW_DEFAULTS:
        return None
    vd = config.VIEW_DEFAULTS[view]
    if not vd.ref:
        return None
    cfg = config.load_masks_config().get(vd.ref)
    if not cfg or not cfg.get("include"):
        return None
    with Image.open(config.refs_dir() / cfg["file"]) as im:
        rw, rh = im.size
    fr = compute_framing(rw, rh, vd.width, vd.height, cfg)
    return polygon_mask(shape_hw, polys_to_canvas(cfg["include"], rw, rh, fr))


def grabcut_alpha(rgb: np.ndarray, view: str | None, iterations: int = 5, max_side: int = 768,
                  bg_threshold: float = DEFAULT_BG_THRESHOLD) -> tuple[np.ndarray, dict]:
    h, w = rgb.shape[:2]
    s = min(1.0, max_side / max(h, w))
    small = cv2.resize(rgb, (int(w * s), int(h * s)), interpolation=cv2.INTER_AREA) if s < 1 else rgb.copy()
    sh, sw = small.shape[:2]
    fg = foreground(small, MaskParams(bg_threshold=bg_threshold), fill=False)
    prior = include_prior(view, (sh, sw))

    gc = np.full((sh, sw), cv2.GC_PR_BGD, np.uint8)
    gc[fg > 0] = cv2.GC_PR_FGD
    k = max(3, int(0.03 * max(sh, sw)))
    kern = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * k + 1,) * 2)
    if prior is not None:
        outside = cv2.dilate(prior, kern) == 0
        gc[outside] = cv2.GC_BGD
        sure = cv2.erode((fg > 0).astype(np.uint8) & (prior > 0).astype(np.uint8), kern)
        gc[sure > 0] = cv2.GC_FGD
    else:
        sure = cv2.erode((fg > 0).astype(np.uint8), kern)
        gc[sure > 0] = cv2.GC_FGD
    b = max(2, int(0.01 * min(sh, sw)))
    gc[:b, :] = cv2.GC_BGD
    gc[-b:, :] = cv2.GC_BGD
    gc[:, :b] = cv2.GC_BGD
    gc[:, -b:] = cv2.GC_BGD

    info = {"method": "grabcut", "seeded_from": "masks.json include polygon" if prior is not None else "border colour"}
    if not (gc == cv2.GC_FGD).any() and not (gc == cv2.GC_PR_FGD).any():
        raise ValueError("no foreground found to seed GrabCut")
    bgd, fgd = np.zeros((1, 65), np.float64), np.zeros((1, 65), np.float64)
    cv2.grabCut(cv2.cvtColor(small, cv2.COLOR_RGB2BGR), gc, None, bgd, fgd, iterations, cv2.GC_INIT_WITH_MASK)
    m = np.where((gc == cv2.GC_FGD) | (gc == cv2.GC_PR_FGD), 255, 0).astype(np.uint8)
    # Keep the biggest component (the cart) and any sizeable pieces. No hole
    # filling: the backdrop seen through the frame and windshield must stay cut.
    n, labels, stats, _ = cv2.connectedComponentsWithStats(m, connectivity=8)
    if n > 1:
        biggest = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
        keep = stats[:, cv2.CC_STAT_AREA] >= 0.02 * stats[biggest, cv2.CC_STAT_AREA]
        keep[0] = False
        m = np.where(keep[labels], 255, 0).astype(np.uint8)
    if s < 1:
        m = cv2.resize(m, (w, h), interpolation=cv2.INTER_LINEAR)
    m = cv2.GaussianBlur(m, (5, 5), 0)
    return m, info


def comfy_bg_models(client: ComfyClient) -> list[str]:
    try:
        return client.node_options("LoadBackgroundRemovalModel", "bg_removal_name")
    except ComfyError:
        return []


def comfy_alpha(image: Path, client: ComfyClient, model: str) -> np.ndarray:
    data = image.read_bytes()
    name = client.upload_image(data, f"cartgfx_bg_{sha256_file(image)[:16]}.png")
    _, imgs = client.run(build_bg_removal_graph(name, model), SAVE_NODE, timeout_s=300)
    mask = np.array(Image.open(io.BytesIO(imgs[0])).convert("L"))
    return mask


def remove_background(image: Path, view: str | None = None, method: str = "auto",
                      client: ComfyClient | None = None, out_path: Path | None = None) -> dict:
    """method: auto (ComfyUI if a model is installed, else GrabCut) | comfy | grabcut."""
    image = Path(image)
    rgb = load_rgb(image)
    view = view or infer_view(image)
    info: dict = {}
    alpha = None
    if method in ("auto", "comfy"):
        client = client or ComfyClient()
        models = comfy_bg_models(client)
        if models:
            alpha = comfy_alpha(image, client, models[0])
            info = {"method": "comfyui RemoveBackground", "model": models[0]}
        elif method == "comfy":
            raise ComfyError("no background-removal model installed in ComfyUI (see tools/cart-gfx/README.md)")
        else:
            info["comfy_note"] = "no background-removal model installed in ComfyUI; used GrabCut"
    if alpha is None:
        alpha, gi = grabcut_alpha(rgb, view)
        info.update(gi)
    if alpha.shape != rgb.shape[:2]:
        alpha = cv2.resize(alpha, (rgb.shape[1], rgb.shape[0]), interpolation=cv2.INTER_LINEAR)
    out = out_path or image.with_name(f"{image.stem}_cut.png")
    Image.fromarray(np.dstack([rgb, alpha]), "RGBA").save(out)
    return {"output": str(out), "view": view, "alpha_coverage": round(float((alpha > 127).mean()), 4), **info}
