"""Recipe records: everything needed to regenerate one output PNG."""
from __future__ import annotations

import json
import re
from datetime import datetime, timezone
from pathlib import Path

from . import config

_MODELS_FILE = Path(__file__).resolve().parent.parent / "models.json"


def known_model_sha256(name: str) -> str | None:
    """sha256 of a model on zeus, from models.json (hashed in place over ssh, read-only)."""
    try:
        data = json.loads(_MODELS_FILE.read_text())
    except (OSError, json.JSONDecodeError):
        return None
    entry = data.get("models", {}).get(name)
    return entry.get("sha256") if entry else None


def recipe_id(view: str, state: str, layer: str, seed: int, when: datetime | None = None) -> str:
    ts = (when or datetime.now(timezone.utc)).strftime("%Y%m%dT%H%M%SZ")
    return f"{view}_{state}_{layer}_s{seed}_{ts}"


def build_recipe(*, rid: str, view: str, state: str, layer: str, seed: int, checkpoint: str,
                 positive: str, negative: str, width: int, height: int, steps: int, cfg: float,
                 sampler: str, scheduler: str, controlnet: dict | None, ref: dict | None,
                 output: str, graph: dict, extra_prompt: str = "", text_check: dict | None = None) -> dict:
    return {
        "id": rid,
        "tool": f"cart-gfx {config.TOOL_VERSION}",
        "created": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "view": view,
        "state": state,
        "layer": layer,
        "seed": seed,
        "model": {"checkpoint": checkpoint, "sha256": known_model_sha256(checkpoint)},
        "prompt": positive,
        "negative": negative,
        "extra_prompt": extra_prompt,
        "sampler": {"steps": steps, "cfg": cfg, "sampler_name": sampler, "scheduler": scheduler,
                    "width": width, "height": height},
        "controlnet": controlnet,
        "ref": ref,
        "output": output,
        "text_check": text_check,
        "comfy_graph": graph,
    }


def save_recipe(recipe: dict, directory: Path | None = None) -> Path:
    d = directory or config.recipes_dir()
    d.mkdir(parents=True, exist_ok=True)
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", recipe["id"]):
        raise ValueError(f"bad recipe id {recipe['id']!r}")
    p = d / f"{recipe['id']}.json"
    p.write_text(json.dumps(recipe, indent=2) + "\n")
    return p


def resolve_recipe_path(ref: str, directory: Path | None = None) -> Path:
    """Accept a recipe id, a file name, or a path."""
    d = directory or config.recipes_dir()
    p = Path(ref)
    if p.is_file():
        return p
    for cand in (d / ref, d / f"{ref}.json"):
        if cand.is_file():
            return cand
    raise FileNotFoundError(f"no recipe {ref!r} in {d}")


def load_recipe(ref: str, directory: Path | None = None) -> dict:
    return json.loads(resolve_recipe_path(ref, directory).read_text())


def list_recipes(directory: Path | None = None, view: str | None = None, state: str | None = None,
                 limit: int = 50) -> list[dict]:
    d = directory or config.recipes_dir()
    rows = []
    for p in sorted(d.glob("*.json"), key=lambda q: q.stat().st_mtime, reverse=True):
        try:
            r = json.loads(p.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        if "id" not in r:
            continue
        if view and r.get("view") != view:
            continue
        if state and r.get("state") != state:
            continue
        tc = r.get("text_check") or {}
        rows.append({"id": r["id"], "view": r.get("view"), "state": r.get("state"), "layer": r.get("layer"),
                     "seed": r.get("seed"), "created": r.get("created"), "output": r.get("output"),
                     "text_flagged": tc.get("flagged")})
        if len(rows) >= limit:
            break
    return rows
