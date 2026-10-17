import cv2
import numpy as np
import pytest
from PIL import Image

from cart_gfx import config
from cart_gfx.bg import grabcut_alpha, remove_background
from cart_gfx.edges import (build_edge_map, compute_framing, keep_mask, polygon_mask, polys_to_canvas,
                            ref_config_from_params)
from cart_gfx.masks import MaskParams, compute_part_mask, fill_holes, foreground, infer_view, make_mask
from cart_gfx.textcheck import text_check_array


# ---------------------------------------------------------------- polygons / framing / edges
def test_polygon_mask_area():
    m = polygon_mask((100, 200), [[[0, 0], [0.5, 0], [0.5, 1], [0, 1]]])
    assert m.dtype == np.uint8 and set(np.unique(m)) == {0, 255}
    assert abs((m > 0).mean() - 0.5) < 0.02


def test_polygon_needs_three_points():
    with pytest.raises(ValueError):
        polygon_mask((10, 10), [[[0, 0], [1, 1]]])


def test_exclude_cuts_holes_in_include():
    cfg = {"include": [[[0, 0], [1, 0], [1, 1], [0, 1]]], "exclude": [[[0.4, 0.4], [0.6, 0.4], [0.6, 0.6], [0.4, 0.6]]]}
    m = keep_mask((100, 100), cfg)
    assert m[50, 50] == 0 and m[10, 10] == 255


def test_full_framing_is_cover_and_centre_crop():
    fr = compute_framing(887, 1108, 832, 1040, {"framing": "full"})
    corners = fr.to_canvas(np.array([[0, 0], [887, 1108]], float))
    assert corners[0][0] <= 0.5 and corners[0][1] <= 0.5
    assert corners[1][0] >= 831.5 and corners[1][1] >= 1039.5


def test_bbox_framing_fits_include_inside_canvas():
    cfg = {"framing": "bbox", "margin": 0.0, "include": [[[0.2, 0.3], [0.8, 0.3], [0.8, 0.6], [0.2, 0.6]]]}
    fr = compute_framing(1000, 1000, 1200, 800, cfg)
    pts = np.array(polys_to_canvas(cfg["include"], 1000, 1000, fr)[0])
    assert pts.min() >= -1e-9 and pts.max() <= 1 + 1e-9
    # wide box (600x300) into 1200x800: width-limited, so it spans the full width
    assert abs(pts[:, 0].min()) < 1e-9 and abs(pts[:, 0].max() - 1) < 1e-9


def test_bad_framing():
    with pytest.raises(ValueError):
        compute_framing(10, 10, 10, 10, {"framing": "stretch"})


def test_edge_map_is_masked_and_reproducible(project):
    cfg = config.load_masks_config()["front34"]
    ref = config.refs_dir() / cfg["file"]
    em = build_edge_map(ref, cfg, 832, 1040)
    assert em.image.shape == (1040, 832)
    assert set(np.unique(em.image)) <= {0, 255}
    assert (em.image > 0).mean() > 0.01  # the cart has edges
    # nothing survives outside the include polygon (mapped to canvas)
    from PIL import Image as _I
    rw, rh = _I.open(ref).size
    inc = polygon_mask((1040, 832), polys_to_canvas(cfg["include"], rw, rh, em.framing))
    inc = cv2.dilate(inc, np.ones((5, 5), np.uint8))
    assert em.image[inc == 0].max(initial=0) == 0
    # rebuilding from the recorded params gives identical bytes (rerender relies on this)
    em2 = build_edge_map(ref, ref_config_from_params(em.params), 832, 1040)
    assert em2.png_bytes() == em.png_bytes()


def test_side_edge_map_drops_dealer_logo(project):
    cfg = config.load_masks_config()["side"]
    ref = config.refs_dir() / cfg["file"]
    from PIL import Image as _I
    rw, rh = _I.open(ref).size
    em = build_edge_map(ref, cfg, 1216, 832)
    # the dealer sign sits above the roof (y < 0.25 of the photo): map that band to canvas
    sign = polygon_mask((832, 1216), polys_to_canvas([[[0.3, 0.15], [0.85, 0.15], [0.85, 0.25], [0.3, 0.25]]],
                                                     rw, rh, em.framing))
    assert em.image[sign > 0].max(initial=0) == 0


# ---------------------------------------------------------------- masks
def synthetic_cart(h=1040, w=832):
    """Grey backdrop, white body slab, white roof bar, dark textured wheels, striped seat block."""
    rng = np.random.default_rng(0)
    img = np.full((h, w, 3), 110, np.uint8)
    img[int(0.55 * h):int(0.75 * h), int(0.15 * w):int(0.85 * w)] = 240              # body
    img[int(0.08 * h):int(0.13 * h), int(0.1 * w):int(0.75 * w)] = 245              # roof
    for i, y in enumerate(range(int(0.38 * h), int(0.55 * h), 12)):                 # seats
        img[y:y + 12, int(0.05 * w):int(0.35 * w)] = 235 if i % 2 else 20
    for cx in (0.3, 0.88):                                                           # wheels
        c = (int(cx * w), int(0.88 * h))
        cv2.circle(img, c, int(0.09 * h), (25, 25, 25), -1)
        tread = rng.integers(0, 2, (h, w)).astype(bool)
        disk = np.zeros((h, w), np.uint8)
        cv2.circle(disk, c, int(0.09 * h), 1, -1)
        img[(disk > 0) & tread] = 90
    return img


def test_foreground_and_fill_holes():
    img = synthetic_cart()
    fg = foreground(img, MaskParams())
    assert fg[int(0.65 * 1040), 416] == 255 and fg[5, 5] == 0
    ring = np.zeros((50, 50), np.uint8)
    cv2.circle(ring, (25, 25), 15, 255, 3)
    assert fill_holes(ring)[25, 25] == 255


def test_body_mask_with_fallback_bands():
    img = synthetic_cart()
    m, info = compute_part_mask(img, "body", None, MaskParams())
    assert info["priors"] == "fallback bands"
    assert m[int(0.65 * 1040), 416] == 255      # body
    assert m[5, 5] == 0                         # backdrop


def test_roof_mask_uses_front34_priors(project):
    img = synthetic_cart()
    m, info = compute_part_mask(img, "roof", "front34", MaskParams())
    assert info["priors"] == "masks.json"
    assert m[int(0.10 * 1040), int(0.35 * 832)] == 255
    assert m[int(0.65 * 1040), 416] == 0        # body is not roof


def test_wheels_mask_finds_textured_dark(project):
    img = synthetic_cart()
    m, _ = compute_part_mask(img, "wheels", None, MaskParams())
    assert m[int(0.88 * 1040), int(0.3 * 832)] == 255
    assert m[int(0.65 * 1040), 416] == 0


def test_mask_params_validation():
    assert MaskParams.from_dict({"white_v": "170"}).white_v == 170
    with pytest.raises(ValueError):
        MaskParams.from_dict({"nope": 1})
    with pytest.raises(ValueError):
        compute_part_mask(synthetic_cart(), "doors", None, MaskParams())


def test_make_mask_writes_files_and_infers_view(project):
    d = project / "art" / "out" / "front34" / "base"
    d.mkdir(parents=True)
    img_path = d / "front34_base_full_s1_x.png"
    Image.fromarray(synthetic_cart()).save(img_path)
    assert infer_view(img_path) == "front34"
    r = make_mask(img_path, "body", fg_source="border")
    assert r["view"] == "front34" and r["foreground_source"] == "border colour"
    m = np.array(Image.open(r["mask"]))
    assert m.shape == (1040, 832) and m.max() == 255
    assert (d / "masks" / "front34_base_full_s1_x_body_overlay.jpg").is_file()


def test_grabcut_fallback_cutout(project, monkeypatch):
    d = project / "art" / "out" / "front34" / "base"
    d.mkdir(parents=True)
    p = d / "c.png"
    Image.fromarray(synthetic_cart()).save(p)
    alpha, info = grabcut_alpha(synthetic_cart(), "front34")
    assert info["method"] == "grabcut" and info["seeded_from"].startswith("masks.json")
    assert alpha[int(0.65 * 1040), 416] > 200 and alpha[3, 3] < 50
    r = remove_background(p, view="front34", method="grabcut")
    out = Image.open(r["output"])
    assert out.mode == "RGBA" and r["method"] == "grabcut"


# ---------------------------------------------------------------- text check
def test_text_check_flags_synthetic_text():
    im = np.full((700, 900, 3), 40, np.uint8)
    cv2.putText(im, "CART DASH 2026", (60, 300), cv2.FONT_HERSHEY_SIMPLEX, 2, (230, 230, 230), 4)
    r = text_check_array(im)
    assert r["flagged"] and r["score"] > 0.5
    x, y, w, h = (r["line_boxes"] or r["word_boxes"])[0]["box_xywh"]
    assert 200 <= y + h and y <= 320


def test_text_check_flags_dark_text_on_white():
    im = np.full((600, 800, 3), 235, np.uint8)
    cv2.putText(im, "Golf Cars since 1992", (40, 300), cv2.FONT_HERSHEY_DUPLEX, 1.4, (40, 40, 40), 2)
    assert text_check_array(im)["flagged"]


def test_text_check_passes_clean_images():
    g = np.tile(np.linspace(20, 60, 900, dtype=np.uint8), (700, 1))
    assert not text_check_array(np.dstack([g] * 3))["flagged"]
    assert not text_check_array(synthetic_cart())["flagged"]


def test_text_check_flags_dealer_logo_photo():
    from conftest import REAL_ROOT
    from cart_gfx.edges import load_rgb
    r = text_check_array(load_rgb(REAL_ROOT / "art" / "refs" / "ref_side.png"))
    assert r["flagged"]
    # the dealer wordmark is above the roof, in the top quarter of the photo
    assert any(b["box_xywh"][1] < 0.25 * 602 for b in r["line_boxes"])
