"""Prompt building from the cart facts in spec section 7.3.5.

Rules baked in:
  * The cart is described generically. No brand, model, dealer or Tesla names
    ever reach the positive prompt (they invite logos and wordmarks).
  * Logos, text, badges and watermarks are always in the negative prompt.
  * States are lighting/overlay cues; layers emphasise one part so it can be
    cut out with make_mask (spec 7.3.3: solve prompt fights with layers).
"""
from __future__ import annotations

from .config import LAYERS, STATES, VIEW_DEFAULTS, VIEWS

# Spec 7.3.5 "cart facts", written without any names.
CART_FACTS = (
    "lifted white electric golf cart, six seats in three rows, front and middle benches facing forward, "
    "rear bench seat facing backward, (flat solid white roof canopy:1.3) on a black frame with black roll bars, "
    "black and white striped two-tone seats, glass windshield with wiper, black brush guard bumper, "
    "(plain black mesh grille:1.1), LED headlights, large black knobby off-road tires on black wheels"
)

# Backdrops. "grey" (default) is for layered assets: the cart is cut out later,
# and a mid-grey sweep separates black tyres and white paint from the
# background far better than charcoal does. "charcoal" is the proven
# full-frame hero look.
BACKDROPS = {
    "grey": "isolated on a plain medium grey seamless studio background",
    "charcoal": "isolated on a dark charcoal seamless studio background",
}
STUDIO_TAIL = "soft rim lighting, subtle floor reflection, photorealistic, automotive photography, high detail"

STATE_CUES = {
    "base": "neutral even studio lighting, headlights off",
    "charging": "soft green glow under the cart from an electric charging cable plugged in, calm green ambient light",
    "lights": "headlights switched on with bright white beams, light glow on the floor in front",
    "night": "night scene, dark moody lighting, headlights on, cool moonlight rim light, deep shadows",
}

LAYER_CUES = {
    "full": "",
    "body": "glossy pure white body panels in focus, clean even paint",
    "roof": "flat pure white roof canopy clearly visible, crisp roof edges",
    "seats": "black and white striped seats in sharp focus, clear stitching",
    "wheels": "large black knobby off-road tires and black wheels in sharp focus",
    "background": "",
}

BACKGROUND_ONLY = ("empty {tone} seamless studio backdrop, no vehicle, soft vignette, subtle floor reflection, "
                   "smooth gradient, photographic, high detail")
BACKGROUND_TONE = {"grey": "medium grey", "charcoal": "dark charcoal"}

BASE_NEGATIVE = (
    "logo, badge, emblem, brand name, text, letters, words, numbers, writing, signature, watermark, "
    "license plate, sticker, decal, people, person, garage, shelves, clutter, tools, cartoon, lowres, "
    "blurry, deformed, extra wheels, missing wheels, two seats only"
)

FORBIDDEN_WORDS = ("bintelli", "tesla", "lester", "garrett", "beyond", "excar")


def validate(view: str, state: str, layer: str) -> None:
    if view not in VIEWS:
        raise ValueError(f"view must be one of {VIEWS}, got {view!r}")
    if state not in STATES:
        raise ValueError(f"state must be one of {STATES}, got {state!r}")
    if layer not in LAYERS:
        raise ValueError(f"layer must be one of {LAYERS}, got {layer!r}")


def check_no_brands(text: str) -> None:
    low = text.lower()
    bad = [w for w in FORBIDDEN_WORDS if w in low]
    if bad:
        raise ValueError(f"prompt contains brand/dealer names {bad}; describe the cart generically")


def build_prompts(view: str, state: str, layer: str = "full", extra: str = "",
                  backdrop: str = "grey") -> tuple[str, str]:
    """Return (positive, negative) for a view/state/layer."""
    validate(view, state, layer)
    if backdrop not in BACKDROPS:
        raise ValueError(f"backdrop must be one of {tuple(BACKDROPS)}, got {backdrop!r}")
    vd = VIEW_DEFAULTS[view]
    if extra:
        check_no_brands(extra)
    if layer == "background":
        parts = [BACKGROUND_ONLY.format(tone=BACKGROUND_TONE[backdrop])]
        if state in ("night",):
            parts.append("night, very dark, faint cool rim light")
        elif state == "charging":
            parts.append("faint green ambient glow on the floor")
        neg = BASE_NEGATIVE + ", golf cart, vehicle, car, wheels"
    else:
        parts = ["studio product render of a " + CART_FACTS, vd.camera, STATE_CUES[state]]
        if LAYER_CUES[layer]:
            parts.append(LAYER_CUES[layer])
        parts += [BACKDROPS[backdrop], STUDIO_TAIL]
        neg = BASE_NEGATIVE
    if extra:
        parts.append(extra)
    if vd.extra_negative:
        neg = neg + ", " + ", ".join(vd.extra_negative)
    pos = ", ".join(p for p in parts if p)
    check_no_brands(pos)
    return pos, neg
