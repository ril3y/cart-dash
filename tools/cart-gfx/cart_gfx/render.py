"""render_view / rerender / gfx_status orchestration."""
from __future__ import annotations

import io
import json
from pathlib import Path

import numpy as np
from PIL import Image

from . import config
from .comfy import SAVE_NODE, ComfyClient, ComfyError, build_render_graph
from .edges import build_edge_map, ref_config_from_params, sha256_bytes, sha256_file
from .masks import MaskParams, compute_part_mask
from .prompts import build_prompts, check_no_brands, validate
from .recipe import (build_recipe, known_model_sha256, load_recipe, recipe_id, resolve_recipe_path,
                     save_recipe)
from .textcheck import text_check_array

MAX_VARIANTS = 4
SEED_MAX = 2**63 - 1  # ComfyUI KSampler seed range (non-negative int64 in practice)


def _edge_store() -> Path:
    return config.recipes_dir() / "edges"


def prepare_control(view: str, client: ComfyClient | None, ref_cfg_override: dict | None = None,
                    width: int | None = None, height: int | None = None, upload: bool = True) -> dict | None:
    """Build the masked edge map for a view, keep a copy, upload it. None for views without a ref."""
    vd = config.VIEW_DEFAULTS[view]
    if not vd.ref:
        return None
    masks_cfg = config.load_masks_config()
    ref_cfg = dict(masks_cfg[vd.ref])
    if ref_cfg_override:
        ref_cfg.update(ref_cfg_override)
    ref_path = config.refs_dir() / masks_cfg[vd.ref]["file"]
    em = build_edge_map(ref_path, ref_cfg, width or vd.width, height or vd.height)
    png = em.png_bytes()
    edge_sha = sha256_bytes(png)
    store = _edge_store()
    store.mkdir(parents=True, exist_ok=True)
    local = store / f"{view}_{edge_sha[:16]}.png"
    if not local.exists():
        local.write_bytes(png)
    uploaded = None
    if upload and client is not None:
        uploaded = client.upload_image(png, f"cartgfx_{view}_{edge_sha[:16]}_canny.png")
    return {"ref": vd.ref, "ref_file": ref_path.name, "ref_sha256": em.ref_sha256, "edge_params": em.params,
            "edge_sha256": edge_sha, "edge_file": str(local.relative_to(config.project_root())),
            "uploaded_as": uploaded, "framing": em.framing.as_dict()}


def _out_path(view: str, state: str, rid: str) -> Path:
    d = config.out_dir() / view / state
    d.mkdir(parents=True, exist_ok=True)
    return d / f"{rid}.png"


def _cut_layer(png_path: Path, view: str, layer: str) -> str | None:
    """For part layers, also save an RGBA cut-out of that part (mask from make_mask rules)."""
    if layer not in config.PARTS:
        return None
    rgb = np.array(Image.open(png_path).convert("RGB"))
    m, _ = compute_part_mask(rgb, layer, view, MaskParams(feather_px=1))
    out = png_path.with_name(png_path.stem + "_layer.png")
    Image.fromarray(np.dstack([rgb, m]), "RGBA").save(out)
    return str(out)


def render_view(view: str, state: str = "base", seed: int = 1, variants: int = 1, layer: str = "full",
                extra_prompt: str = "", checkpoint: str | None = None, cn_strength: float | None = None,
                cn_end: float | None = None, steps: int | None = None, cfg: float | None = None,
                text_policy: str = "flag", backdrop: str = "grey", client: ComfyClient | None = None) -> dict:
    validate(view, state, layer)
    if not 1 <= variants <= MAX_VARIANTS:
        raise ValueError(f"variants must be 1..{MAX_VARIANTS}")
    if not 0 <= seed <= SEED_MAX - MAX_VARIANTS:
        raise ValueError("seed out of range")
    if text_policy not in ("flag", "reject"):
        raise ValueError("text_policy must be 'flag' or 'reject'")
    vd = config.VIEW_DEFAULTS[view]
    client = client or ComfyClient()
    ckpt = checkpoint or config.DEFAULT_CHECKPOINT
    if extra_prompt:
        check_no_brands(extra_prompt)
    pos, neg = build_prompts(view, state, layer, extra_prompt, backdrop)
    steps_v, cfg_v = steps or vd.steps, cfg if cfg is not None else vd.cfg
    strength = cn_strength if cn_strength is not None else vd.cn_strength
    end = cn_end if cn_end is not None else vd.cn_end

    # The background layer is an empty backdrop: no ControlNet.
    control = prepare_control(view, client) if layer != "background" else None
    cn_settings = None
    if control:
        cn_settings = {"model": config.DEFAULT_CONTROLNET, "sha256": known_model_sha256(config.DEFAULT_CONTROLNET),
                       "union_type": config.UNION_TYPE_CANNY, "strength": strength, "start": 0.0, "end": end,
                       "edge_sha256": control["edge_sha256"], "edge_file": control["edge_file"]}

    results = []
    for i in range(variants):
        s = seed + i
        graph = build_render_graph(checkpoint=ckpt, positive=pos, negative=neg, width=vd.width, height=vd.height,
                                   seed=s, steps=steps_v, cfg=cfg_v, sampler=vd.sampler, scheduler=vd.scheduler,
                                   controlnet=config.DEFAULT_CONTROLNET if control else None,
                                   control_image=control["uploaded_as"] if control else None,
                                   cn_strength=strength, cn_end=end)
        prompt_id, imgs = client.run(graph, SAVE_NODE)
        rid = recipe_id(view, state, layer, s)
        out = _out_path(view, state, rid)
        out.write_bytes(imgs[0])
        tc = text_check_array(np.array(Image.open(io.BytesIO(imgs[0])).convert("RGB")))
        rejected = False
        if tc["flagged"] and text_policy == "reject":
            rej = out.parent / "rejected"
            rej.mkdir(exist_ok=True)
            out = out.rename(rej / out.name)
            rejected = True
        layer_png = None if rejected else _cut_layer(out, view, layer)
        ref_block = None
        if control:
            ref_block = {k: control[k] for k in ("ref", "ref_file", "ref_sha256", "edge_params", "framing")}
        rec = build_recipe(rid=rid, view=view, state=state, layer=layer, seed=s, checkpoint=ckpt, positive=pos,
                           negative=neg, width=vd.width, height=vd.height, steps=steps_v, cfg=cfg_v,
                           sampler=vd.sampler, scheduler=vd.scheduler, controlnet=cn_settings, ref=ref_block,
                           output=str(out.relative_to(config.project_root())), graph=graph,
                           extra_prompt=extra_prompt, text_check={k: tc[k] for k in ("flagged", "score", "method")})
        rec["backdrop"] = backdrop
        rec["comfy_prompt_id"] = prompt_id
        rec["output_sha256"] = sha256_file(out)
        if layer_png:
            rec["layer_png"] = str(Path(layer_png).relative_to(config.project_root()))
        rp = save_recipe(rec)
        results.append({"image": str(out), "recipe": str(rp), "seed": s, "rejected_for_text": rejected,
                        "text_check": {k: tc[k] for k in ("flagged", "score", "line_boxes", "word_boxes")},
                        "layer_png": layer_png})
    return {"view": view, "state": state, "layer": layer, "prompt": pos, "negative": neg,
            "controlnet": cn_settings, "results": results}


def rerender(recipe_ref: str, client: ComfyClient | None = None, out_suffix: str = "_rerender") -> dict:
    """Re-run a recipe exactly: rebuild the edge map from the recorded params, check
    the reference hash, re-upload, and submit the recorded graph."""
    rec = load_recipe(recipe_ref)
    client = client or ComfyClient()
    graph = json.loads(json.dumps(rec["comfy_graph"]))
    warnings = []
    ref = rec.get("ref")
    if ref:
        ref_path = config.refs_dir() / ref["ref_file"]
        now = sha256_file(ref_path)
        if now != ref["ref_sha256"]:
            warnings.append(f"reference {ref['ref_file']} changed since the recipe (sha256 {now[:12]} != "
                            f"{ref['ref_sha256'][:12]}); the edge map will differ")
        params = ref["edge_params"]
        em = build_edge_map(ref_path, ref_config_from_params(params), params["width"], params["height"])
        png = em.png_bytes()
        want = (rec.get("controlnet") or {}).get("edge_sha256")
        if want and sha256_bytes(png) != want:
            stored = config.project_root() / rec["controlnet"]["edge_file"]
            if stored.exists() and sha256_file(stored) == want:
                png = stored.read_bytes()
                warnings.append("rebuilt edge map differed (OpenCV version?); used the stored copy")
            else:
                warnings.append("rebuilt edge map differs from the recorded one and no stored copy matches")
        name = client.upload_image(png, f"cartgfx_{rec['view']}_{sha256_bytes(png)[:16]}_canny.png")
        for node in graph.values():
            if node.get("class_type") == "LoadImage":
                node["inputs"]["image"] = name
    prompt_id, imgs = client.run(graph, SAVE_NODE)
    orig = config.project_root() / rec["output"]
    out = orig.with_name(orig.stem + out_suffix + ".png")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(imgs[0])
    same = None
    if orig.exists():
        a = np.asarray(Image.open(orig).convert("RGB"), np.int16)
        b = np.asarray(Image.open(out).convert("RGB"), np.int16)
        same = {"identical": bool(a.shape == b.shape and not np.any(a != b)),
                "mean_abs_diff": float(np.abs(a - b).mean()) if a.shape == b.shape else None}
    return {"recipe": str(resolve_recipe_path(recipe_ref)), "image": str(out), "comfy_prompt_id": prompt_id,
            "compare_to_original": same, "warnings": warnings}


def gfx_status(client: ComfyClient | None = None) -> dict:
    client = client or ComfyClient(timeout=10)
    out: dict = {"comfy_url": client.base, "reachable": False}
    try:
        stats = client.system_stats()
    except ComfyError as e:
        out["error"] = str(e)
        return out
    out["reachable"] = True
    sysd = stats.get("system", {})
    out["comfyui_version"] = sysd.get("comfyui_version")
    out["pytorch"] = sysd.get("pytorch_version")
    out["ram_free_gb"] = round(sysd.get("ram_free", 0) / 2**30, 2)
    out["gpus"] = [{"name": d.get("name"), "vram_total_gb": round(d.get("vram_total", 0) / 2**30, 2),
                    "vram_free_gb": round(d.get("vram_free", 0) / 2**30, 2)} for d in stats.get("devices", [])]
    try:
        q = client.queue()
        out["queue"] = {"running": len(q.get("queue_running", [])), "pending": len(q.get("queue_pending", []))}
    except ComfyError:
        pass
    for key, node, inp in (("checkpoints", "CheckpointLoaderSimple", "ckpt_name"),
                           ("controlnets", "ControlNetLoader", "control_net_name"),
                           ("bg_removal_models", "LoadBackgroundRemovalModel", "bg_removal_name"),
                           ("upscale_models", "UpscaleModelLoader", "model_name")):
        try:
            out[key] = client.node_options(node, inp)
        except ComfyError as e:
            out[key] = f"error: {e}"
    out["bg_removal_nodes"] = client.has_node("RemoveBackground")
    missing = [m for m in (config.DEFAULT_CHECKPOINT,) if m not in (out.get("checkpoints") or [])]
    missing += [m for m in (config.DEFAULT_CONTROLNET,) if m not in (out.get("controlnets") or [])]
    out["missing_required_models"] = missing
    out["remove_background_method"] = "comfyui" if out.get("bg_removal_models") else "grabcut fallback"
    return out
