"""cart-gfx MCP server: Cart Dash art on zeus's ComfyUI.

Run by Claude Code via cart-dash/.mcp.json:
    tools/cart-gfx/.venv/bin/python tools/cart-gfx/server.py
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from mcp.server.fastmcp import FastMCP  # noqa: E402

from cart_gfx import config  # noqa: E402
from cart_gfx import bg as bg_mod  # noqa: E402
from cart_gfx import masks as masks_mod  # noqa: E402
from cart_gfx import recipe as recipe_mod  # noqa: E402
from cart_gfx import render as render_mod  # noqa: E402
from cart_gfx.edges import load_rgb  # noqa: E402
from cart_gfx.textcheck import text_check_array  # noqa: E402

mcp = FastMCP(
    "cart-gfx",
    instructions=(
        "Art for Cart Dash (golf-cart head-unit launcher) rendered on zeus's ComfyUI "
        f"({config.comfy_url()}). Renders use the owner's reference photos as a masked canny "
        "ControlNet. Outputs go to cart-dash/art/out/<view>/<state>/, recipes to art/recipes/. "
        "Never put brand, dealer or Tesla names in prompts; check results with text_check."
    ),
)


def _resolve_image(image: str) -> Path:
    p = Path(image)
    if not p.is_absolute():
        p = config.project_root() / p
    if not p.is_file():
        raise FileNotFoundError(f"image not found: {p}")
    return p


@mcp.tool()
def gfx_status() -> dict:
    """ComfyUI reachability, GPU/VRAM, queue, and installed checkpoints, ControlNets,
    background-removal and upscale models."""
    return render_mod.gfx_status()


@mcp.tool()
def render_view(view: str, state: str = "base", seed: int = 1, variants: int = 1, layer: str = "full",
                extra_prompt: str = "", cn_strength: float | None = None, cn_end: float | None = None,
                steps: int | None = None, cfg: float | None = None, text_policy: str = "flag",
                backdrop: str = "grey") -> dict:
    """Render the cart.

    view: front34 | side | rear34 | top. state: base | charging | lights | night.
    layer: full | body | roof | seats | wheels | background (part layers emphasise that
    part in the prompt and also save an RGBA cut-out "<name>_layer.png"; background is an
    empty backdrop without ControlNet). variants 1..4 use seeds seed..seed+variants-1.
    cn_strength / cn_end / steps / cfg override the per-view defaults (front34 = proven
    recipe 0.8 / 0.55 / 30 / 5.5). text_policy: flag (default) or reject (moves images the
    heuristic text check flags into a rejected/ folder). backdrop: grey (default; best for
    masks and cut-outs) | charcoal (the proven full-frame hero look). ~20-60 s per variant.
    """
    return render_mod.render_view(view, state, seed, variants, layer, extra_prompt=extra_prompt,
                                  cn_strength=cn_strength, cn_end=cn_end, steps=steps, cfg=cfg,
                                  text_policy=text_policy, backdrop=backdrop)


@mcp.tool()
def make_mask(image: str, part: str, view: str | None = None, thresholds: dict | None = None) -> dict:
    """Mask one part (body | roof | seats | wheels) of a render for runtime recolouring.

    v1 = colour/brightness rules inside region priors from art/refs/masks.json (see
    cart_gfx/masks.py for limits). view is inferred from the path under art/out/<view>/.
    thresholds may override: bg_threshold, white_v, white_s, dark_v, prior_dilate,
    open_px, close_px, min_area, feather_px. Writes <image dir>/masks/<stem>_<part>.png
    and an overlay JPEG for checking.
    """
    return masks_mod.make_mask(_resolve_image(image), part, view, thresholds)


@mcp.tool()
def remove_background(image: str, view: str | None = None, method: str = "auto") -> dict:
    """Cut the cart out to an RGBA PNG (<stem>_cut.png).

    method: auto (ComfyUI RemoveBackground if a model such as BiRefNet is installed, else
    local OpenCV GrabCut seeded from the reference include polygon) | comfy | grabcut.
    """
    return bg_mod.remove_background(_resolve_image(image), view, method)


@mcp.tool()
def text_check(image: str) -> dict:
    """Heuristic (not OCR) check for text, wordmarks and logos. flagged=true means look at
    the image; a pass means probably clean. Returns suspicious boxes (x, y, w, h)."""
    return text_check_array(load_rgb(_resolve_image(image)))


@mcp.tool()
def list_recipes(view: str | None = None, state: str | None = None, limit: int = 50) -> list[dict]:
    """List saved render recipes (newest first), optionally filtered by view/state."""
    return recipe_mod.list_recipes(view=view, state=state, limit=limit)


@mcp.tool()
def rerender(recipe: str) -> dict:
    """Re-run a saved recipe (id, file name or path) exactly and compare with the original output."""
    return render_mod.rerender(recipe)


def main() -> None:
    mcp.run()


if __name__ == "__main__":
    main()
