import io
import json

import numpy as np
import pytest
from PIL import Image

from cart_gfx import config, prompts, recipe
from cart_gfx.comfy import SAVE_NODE, build_bg_removal_graph, build_render_graph
from cart_gfx.render import render_view, rerender


# ---------------------------------------------------------------- prompts
def test_prompt_has_cart_facts_and_view():
    pos, neg = prompts.build_prompts("front34", "base")
    for fact in ("six seats in three rows", "rear bench seat facing backward", "white roof canopy",
                 "black frame", "striped", "knobby", "brush guard"):
        assert fact in pos
    assert "three-quarter front view" in pos
    for bad in ("logo", "text", "watermark", "emblem", "license plate"):
        assert bad in neg


@pytest.mark.parametrize("view", config.VIEWS)
@pytest.mark.parametrize("state", config.STATES)
@pytest.mark.parametrize("layer", config.LAYERS)
def test_every_combination_is_brand_free(view, state, layer):
    pos, neg = prompts.build_prompts(view, state, layer)
    low = pos.lower()
    for word in prompts.FORBIDDEN_WORDS:
        assert word not in low
    assert "logo" in neg


def test_states_change_the_prompt():
    seen = {prompts.build_prompts("side", s)[0] for s in config.STATES}
    assert len(seen) == len(config.STATES)
    assert "green" in prompts.build_prompts("side", "charging")[0]
    assert "headlights switched on" in prompts.build_prompts("side", "lights")[0]


def test_background_layer_has_no_cart():
    pos, neg = prompts.build_prompts("front34", "base", "background")
    assert "golf cart" not in pos and "no vehicle" in pos
    assert "golf cart" in neg


def test_backdrop_choice():
    assert "medium grey" in prompts.build_prompts("front34", "base")[0]
    assert "dark charcoal" in prompts.build_prompts("front34", "base", backdrop="charcoal")[0]
    with pytest.raises(ValueError):
        prompts.build_prompts("front34", "base", backdrop="pink")


@pytest.mark.parametrize("args", [("hero", "base", "full"), ("side", "rainy", "full"), ("side", "base", "doors")])
def test_invalid_inputs_rejected(args):
    with pytest.raises(ValueError):
        prompts.build_prompts(*args)


def test_brand_names_in_extra_prompt_rejected():
    with pytest.raises(ValueError):
        prompts.build_prompts("front34", "base", extra="Bintelli Beyond badge")
    with pytest.raises(ValueError):
        prompts.build_prompts("front34", "base", extra="like a TESLA")


# ---------------------------------------------------------------- graphs
def test_render_graph_matches_proven_recipe():
    g = build_render_graph(checkpoint="RealVisXL_V5.0_fp16.safetensors", positive="p", negative="n",
                           width=832, height=1040, seed=7, steps=30, cfg=5.5, sampler="dpmpp_2m",
                           scheduler="karras", controlnet="cn.safetensors", control_image="edge.png",
                           cn_strength=0.8, cn_end=0.55)
    assert g["15"]["class_type"] == "ControlNetApplyAdvanced"
    assert g["15"]["inputs"]["strength"] == 0.8 and g["15"]["inputs"]["end_percent"] == 0.55
    assert g["14"]["inputs"]["type"] == config.UNION_TYPE_CANNY
    ks = g["3"]["inputs"]
    assert (ks["steps"], ks["cfg"], ks["sampler_name"], ks["scheduler"], ks["seed"]) == (30, 5.5, "dpmpp_2m", "karras", 7)
    assert ks["positive"] == ["15", 0] and ks["negative"] == ["15", 1]
    assert g[SAVE_NODE]["class_type"] == "PreviewImage"
    json.dumps(g)


def test_render_graph_without_control():
    g = build_render_graph(checkpoint="c", positive="p", negative="n", width=832, height=1216, seed=1,
                           steps=30, cfg=5.5, sampler="dpmpp_2m", scheduler="karras")
    assert "15" not in g and "10" not in g
    assert g["3"]["inputs"]["positive"] == ["6", 0]
    with pytest.raises(ValueError):
        build_render_graph(checkpoint="c", positive="p", negative="n", width=8, height=8, seed=1, steps=1,
                           cfg=1, sampler="s", scheduler="k", control_image="x.png")


def test_bg_removal_graph():
    g = build_bg_removal_graph("in.png", "birefnet.safetensors")
    assert g["2"]["inputs"]["bg_removal_name"] == "birefnet.safetensors"
    assert g["3"]["class_type"] == "RemoveBackground"
    assert g[SAVE_NODE]["inputs"]["images"] == ["4", 0]


# ---------------------------------------------------------------- recipes
def test_recipe_roundtrip_and_listing(project):
    rid = recipe.recipe_id("side", "night", "full", 42)
    rec = recipe.build_recipe(rid=rid, view="side", state="night", layer="full", seed=42,
                              checkpoint="RealVisXL_V5.0_fp16.safetensors", positive="p", negative="n",
                              width=1216, height=832, steps=30, cfg=5.5, sampler="dpmpp_2m", scheduler="karras",
                              controlnet=None, ref=None, output="art/out/x.png", graph={"1": {}},
                              text_check={"flagged": True, "score": 0.9, "method": "m"})
    assert rec["model"]["sha256"].startswith("6a35a785")
    path = recipe.save_recipe(rec)
    assert path.parent == project / "art" / "recipes"
    assert recipe.load_recipe(rid)["seed"] == 42
    assert recipe.load_recipe(path.name)["view"] == "side"
    rows = recipe.list_recipes(view="side")
    assert rows[0]["id"] == rid and rows[0]["text_flagged"] is True
    assert recipe.list_recipes(view="front34") == []
    with pytest.raises(FileNotFoundError):
        recipe.load_recipe("nope")


def test_recipe_id_must_be_safe(project):
    with pytest.raises(ValueError):
        recipe.save_recipe({"id": "../escape"})


# ---------------------------------------------------------------- render_view with a fake ComfyUI
class FakeClient:
    base = "fake://comfy"

    def __init__(self):
        self.uploads, self.graphs = [], []

    def upload_image(self, data, filename, overwrite=True):
        self.uploads.append((filename, data))
        return filename

    def run(self, graph, save_node, timeout_s=900):
        self.graphs.append(graph)
        w = graph["5"]["inputs"]["width"]
        h = graph["5"]["inputs"]["height"]
        rng = np.random.default_rng(graph["3"]["inputs"]["seed"])
        img = np.full((h, w, 3), 120, np.uint8)
        img[h // 4: 3 * h // 4, w // 4: 3 * w // 4] = 235  # a "white cart"
        img += rng.integers(0, 3, img.shape, dtype=np.uint8)
        buf = io.BytesIO()
        Image.fromarray(img).save(buf, "PNG")
        return "pid-%d" % len(self.graphs), [buf.getvalue()]


def test_render_view_writes_pngs_and_recipes(project):
    fc = FakeClient()
    res = render_view("front34", "charging", seed=100, variants=2, client=fc)
    assert [r["seed"] for r in res["results"]] == [100, 101]
    assert len(fc.uploads) == 1 and fc.uploads[0][0].startswith("cartgfx_front34_")
    for r in res["results"]:
        img = project / "art" / "out" / "front34" / "charging"
        assert str(img) in r["image"]
        rec = json.loads(open(r["recipe"]).read())
        assert rec["controlnet"]["strength"] == 0.8 and rec["controlnet"]["end"] == 0.55
        assert rec["controlnet"]["sha256"].startswith("9fae2e50")
        assert len(rec["ref"]["ref_sha256"]) == 64
        assert rec["ref"]["edge_params"]["exclude"], "garage/badge exclusions must be recorded"
        assert rec["text_check"]["flagged"] is False
        assert rec["comfy_graph"]["3"]["inputs"]["seed"] == rec["seed"]
    assert (project / res["controlnet"]["edge_file"]).is_file()


def test_render_view_top_has_no_controlnet(project):
    fc = FakeClient()
    res = render_view("top", "night", seed=5, client=fc)
    assert res["controlnet"] is None and fc.uploads == []
    assert "15" not in fc.graphs[0]


def test_render_view_part_layer_saves_cutout(project):
    res = render_view("front34", "base", seed=9, layer="body", client=FakeClient())
    lp = res["results"][0]["layer_png"]
    assert lp and Image.open(lp).mode == "RGBA"


def test_render_view_validates(project):
    with pytest.raises(ValueError):
        render_view("front34", "base", variants=5, client=FakeClient())
    with pytest.raises(ValueError):
        render_view("front34", "base", text_policy="ignore", client=FakeClient())


def test_rerender_reuses_recorded_graph(project):
    fc = FakeClient()
    first = render_view("side", "base", seed=77, client=fc)
    rid = json.loads(open(first["results"][0]["recipe"]).read())["id"]
    out = rerender(rid, client=fc)
    assert out["warnings"] == []
    assert out["compare_to_original"]["identical"] is True
    assert fc.graphs[-1]["3"]["inputs"]["seed"] == 77
