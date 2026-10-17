"""Paths, ComfyUI endpoint and per-view render defaults for cart-gfx."""
from __future__ import annotations

import json
import os
from dataclasses import dataclass, field
from pathlib import Path

TOOL_VERSION = "0.1.0"

# tools/cart-gfx/cart_gfx/config.py -> cart-dash root is three levels up.
_DEFAULT_ROOT = Path(__file__).resolve().parents[3]


def project_root() -> Path:
    return Path(os.environ.get("CART_GFX_ROOT", _DEFAULT_ROOT)).resolve()


def art_dir() -> Path:
    return project_root() / "art"


def refs_dir() -> Path:
    return art_dir() / "refs"


def out_dir() -> Path:
    return art_dir() / "out"


def recipes_dir() -> Path:
    return art_dir() / "recipes"


def masks_config_path() -> Path:
    return refs_dir() / "masks.json"


def comfy_url() -> str:
    # zeus LXC 107 ("comfyui"). research-comfyui.md is stale; see spec section 7.3.
    return os.environ.get("CART_GFX_COMFY_URL", "http://192.168.1.152:8188").rstrip("/")


VIEWS = ("front34", "side", "rear34", "top")
STATES = ("base", "charging", "lights", "night")
LAYERS = ("full", "body", "roof", "seats", "wheels", "background")
PARTS = ("body", "roof", "seats", "wheels")

DEFAULT_CHECKPOINT = "RealVisXL_V5.0_fp16.safetensors"
DEFAULT_CONTROLNET = "controlnet-union-sdxl-1.0-promax.safetensors"
UNION_TYPE_CANNY = "canny/lineart/anime_lineart/mlsd"


@dataclass(frozen=True)
class ViewDefaults:
    """Render defaults for one view. The front34 numbers are the proven recipe."""

    ref: str | None          # key in masks.json / file art/refs/ref_<ref>.png; None = no ControlNet
    width: int
    height: int
    cn_strength: float = 0.8
    cn_end: float = 0.55
    steps: int = 30
    cfg: float = 5.5
    sampler: str = "dpmpp_2m"
    scheduler: str = "karras"
    camera: str = ""
    extra_negative: tuple[str, ...] = field(default_factory=tuple)


VIEW_DEFAULTS: dict[str, ViewDefaults] = {
    "front34": ViewDefaults(ref="front34", width=832, height=1040,
                            camera="three-quarter front view"),
    "side": ViewDefaults(ref="side", width=1216, height=832,
                         camera="side profile view, driver side, full length of the cart"),
    # The only rear reference is a close, partial shot of the rear seat, so it
    # guides weakly; the prompt carries most of the composition.
    "rear34": ViewDefaults(ref="rear_seat", width=832, height=1040, cn_strength=0.5, cn_end=0.4,
                           camera="three-quarter rear view showing the rear-facing back seat"),
    # No top-down reference photo exists: text-to-image only.
    "top": ViewDefaults(ref=None, width=832, height=1216,
                        camera="top-down orthographic view from directly above, roof canopy seen from above",
                        extra_negative=("perspective", "side view")),
}


def load_masks_config(path: Path | None = None) -> dict:
    p = path or masks_config_path()
    with open(p, encoding="utf-8") as f:
        return json.load(f)
