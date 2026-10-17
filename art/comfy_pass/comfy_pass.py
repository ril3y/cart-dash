"""Photoreal studio pass over the Blender renders via ComfyUI's HTTP API.

The Blender beauty render is both the img2img init (moderate denoise) and the
ControlNet guide (controlnet-union-sdxl promax: depth from Blender's Z pass + canny
from the render), so the geometry stays aligned with the Blender masks. The result is
scaled back to the render's native size and cut out with the render's own alpha.

  python3 comfy_pass.py run  <view> [--denoise 0.4] [--depth 0.6] [--canny 0.5] [--seed N] [--tag T] [--outdir DIR]
  python3 comfy_pass.py check <view> <result.png>      # alignment vs masks/<view>/body_paint.png

Views: front_lights_off front_lights_on side side_xray. Depth guides (depth/) come from
`render_views.py -- front side side_xray --depth --out DIR` (DIR/depth/<view>.png).
Only the ComfyUI API is used (upload, /prompt, /history, /view); nothing is installed.
"""
import argparse
import io
import json
import os
import sys
import time
import uuid

import cv2
import numpy as np
import requests
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
BLEND_OUT = os.path.join(HERE, '..', 'blender', 'out')
SERVER = os.environ.get('COMFY', 'http://192.168.1.152:8188')
BG = (236, 237, 239)          # plain light studio grey
SCALE = 0.8                   # native render -> SDXL working size (multiples of 8)

# view -> (beauty png, shadow png, mask dir, depth guide name)
VIEWS = {
    'front_lights_off': ('front_lights_off.png', 'front_shadow.png', 'front', 'front'),
    'front_lights_on': ('front_lights_on.png', 'front_shadow.png', 'front', 'front'),
    'side': ('side.png', 'side_shadow.png', 'side', 'side'),
    'side_xray': ('side_xray.png', None, 'side_xray', 'side_xray'),
}

POSITIVE = (
    'professional studio product photograph of a white electric golf cart, lifted, '
    'glossy white painted body panels with a black pinstripe, black powder-coated tubular frame, '
    'black seats with thin white piping, black knobby off-road tires, gloss black alloy wheels, '
    'clear glass windshield, white roof, plain light grey seamless studio backdrop, softbox lighting, '
    'realistic materials, sharp focus, high detail, photorealistic')
NEGATIVE = (
    'text, logo, watermark, letters, words, emblem, badge, brand, signature, license plate, people, '
    'cartoon, illustration, cgi, 3d render, plastic toy, blurry, deformed, distorted wheels, '
    'extra wheels, cluttered background, garage, floor tiles, grass')
XRAY_POS = ('studio product photograph, technical cutaway of a white electric golf cart with translucent '
            'ghosted body panels, black frame visible, teal battery pack under the middle seat, '
            'plain light grey seamless backdrop, clean, photorealistic')


def compose(view):
    """Init image: beauty (+ contact shadow) over plain studio grey, at working size."""
    beauty, shadow, _, _ = VIEWS[view]
    im = Image.open(os.path.join(BLEND_OUT, beauty)).convert('RGBA')
    out = Image.new('RGBA', im.size, BG + (255,))
    if shadow:
        out = Image.alpha_composite(out, Image.open(os.path.join(BLEND_OUT, shadow)).convert('RGBA'))
    out = Image.alpha_composite(out, im).convert('RGB')
    w, h = (int(round(v * SCALE / 8)) * 8 for v in im.size)
    return out.resize((w, h), Image.LANCZOS), im.size


def upload(img, name):
    buf = io.BytesIO()
    img.save(buf, 'PNG')
    r = requests.post(f'{SERVER}/upload/image', files={'image': (name, buf.getvalue(), 'image/png')},
                      data={'overwrite': 'true'}, timeout=60)
    r.raise_for_status()
    return r.json()['name']


def workflow(init_name, depth_name, a):
    pos = XRAY_POS if a.view == 'side_xray' else POSITIVE
    return {
        '1': {'class_type': 'CheckpointLoaderSimple', 'inputs': {'ckpt_name': 'RealVisXL_V5.0_fp16.safetensors'}},
        '2': {'class_type': 'CLIPTextEncode', 'inputs': {'clip': ['1', 1], 'text': pos}},
        '3': {'class_type': 'CLIPTextEncode', 'inputs': {'clip': ['1', 1], 'text': NEGATIVE}},
        '4': {'class_type': 'LoadImage', 'inputs': {'image': init_name}},
        '5': {'class_type': 'LoadImage', 'inputs': {'image': depth_name}},
        '6': {'class_type': 'ControlNetLoader', 'inputs': {'control_net_name': 'controlnet-union-sdxl-1.0-promax.safetensors'}},
        '7': {'class_type': 'SetUnionControlNetType', 'inputs': {'control_net': ['6', 0], 'type': 'depth'}},
        '8': {'class_type': 'SetUnionControlNetType', 'inputs': {'control_net': ['6', 0], 'type': 'canny/lineart/anime_lineart/mlsd'}},
        '9': {'class_type': 'Canny', 'inputs': {'image': ['4', 0], 'low_threshold': a.canny_lo, 'high_threshold': a.canny_hi}},
        '10': {'class_type': 'ControlNetApplyAdvanced', 'inputs': {
            'positive': ['2', 0], 'negative': ['3', 0], 'control_net': ['7', 0], 'image': ['5', 0],
            'strength': a.depth, 'start_percent': 0.0, 'end_percent': a.end, 'vae': ['1', 2]}},
        '11': {'class_type': 'ControlNetApplyAdvanced', 'inputs': {
            'positive': ['10', 0], 'negative': ['10', 1], 'control_net': ['8', 0], 'image': ['9', 0],
            'strength': a.canny, 'start_percent': 0.0, 'end_percent': a.end, 'vae': ['1', 2]}},
        '12': {'class_type': 'VAEEncode', 'inputs': {'pixels': ['4', 0], 'vae': ['1', 2]}},
        '13': {'class_type': 'KSampler', 'inputs': {
            'model': ['1', 0], 'positive': ['11', 0], 'negative': ['11', 1], 'latent_image': ['12', 0],
            'seed': a.seed, 'steps': a.steps, 'cfg': a.cfg, 'sampler_name': 'dpmpp_2m', 'scheduler': 'karras',
            'denoise': a.denoise}},
        '14': {'class_type': 'VAEDecode', 'inputs': {'samples': ['13', 0], 'vae': ['1', 2]}},
        '15': {'class_type': 'SaveImage', 'inputs': {'images': ['14', 0], 'filename_prefix': f'cartpass_{a.view}'}},
    }


def queue(wf):
    cid = uuid.uuid4().hex
    r = requests.post(f'{SERVER}/prompt', json={'prompt': wf, 'client_id': cid}, timeout=60)
    if r.status_code != 200:
        sys.exit(f'prompt rejected: {r.text[:2000]}')
    pid = r.json()['prompt_id']
    t0 = time.time()
    while True:
        h = requests.get(f'{SERVER}/history/{pid}', timeout=30).json()
        if pid in h:
            st = h[pid].get('status', {})
            if st.get('status_str') == 'error':
                sys.exit(f'comfy error: {json.dumps(st)[:2000]}')
            for node in h[pid]['outputs'].values():
                for im in node.get('images', []):
                    r = requests.get(f'{SERVER}/view', params=im, timeout=60)
                    return Image.open(io.BytesIO(r.content)).convert('RGB'), time.time() - t0
        time.sleep(2)


def finalize(view, img, size):
    """Back to native size, cut out with the Blender alpha (no background-removal model needed)."""
    beauty = VIEWS[view][0]
    alpha = np.asarray(Image.open(os.path.join(BLEND_OUT, beauty)).convert('RGBA'))[..., 3]
    rgb = np.asarray(img.resize(size, Image.LANCZOS))
    return Image.fromarray(np.dstack([rgb, alpha]), 'RGBA'), img.resize(size, Image.LANCZOS)


def grad(lum):
    gx = cv2.Sobel(lum, cv2.CV_32F, 1, 0, ksize=3)
    gy = cv2.Sobel(lum, cv2.CV_32F, 0, 1, ksize=3)
    return np.hypot(gx, gy)


def check(view, path):
    """Alignment of a result (flat or RGBA, native size) against the body_paint mask.

    - edge hit rate: share of mask-boundary pixels with a strong image edge within 1 px,
      for the Blender beauty (reference) and the result
    - best shift: integer offset (+-8 px) maximising the correlation between the result's
      gradient and the Blender render's gradient (0,0 = no drift)"""
    _, _, mdir, _ = VIEWS[view]
    mask = np.asarray(Image.open(os.path.join(BLEND_OUT, 'masks', mdir, 'body_paint.png'))) > 127
    bd = cv2.morphologyEx(mask.astype(np.uint8), cv2.MORPH_GRADIENT, np.ones((3, 3), np.uint8)) > 0
    ref, _ = compose(view)
    ref = np.asarray(ref.resize(mask.shape[::-1], Image.LANCZOS).convert('L'), np.float32)
    res = Image.open(path)
    if res.mode == 'RGBA':
        bg = Image.new('RGBA', res.size, BG + (255,))
        res = Image.alpha_composite(bg, res)
    res = np.asarray(res.convert('L'), np.float32)
    out = {}
    for name, lum in (('blender', ref), ('result', res)):
        g = grad(lum)
        strong = g > np.percentile(g[mask | bd], 90)
        near = cv2.dilate(strong.astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
        out[name + '_edge_hit'] = round(float(near[bd].mean()), 3)
    ga, gb = grad(ref), grad(res)
    best, bs = None, (0, 0)
    for dy in range(-8, 9):
        for dx in range(-8, 9):
            c = float((ga[8:-8, 8:-8] * np.roll(gb, (dy, dx), (0, 1))[8:-8, 8:-8]).sum())
            if best is None or c > best:
                best, bs = c, (dx, dy)
    out['best_shift_px'] = bs
    # body region should stay white paint
    out['body_mean_lum'] = round(float(res[mask].mean()), 1)
    return out


def overlay(view, path, dst):
    """Result with the body_paint mask outline in red, for eyeballing alignment."""
    _, _, mdir, _ = VIEWS[view]
    mask = (np.asarray(Image.open(os.path.join(BLEND_OUT, 'masks', mdir, 'body_paint.png'))) > 127).astype(np.uint8)
    bd = cv2.morphologyEx(mask, cv2.MORPH_GRADIENT, np.ones((3, 3), np.uint8)) > 0
    im = Image.open(path).convert('RGBA')
    im = np.asarray(Image.alpha_composite(Image.new('RGBA', im.size, BG + (255,)), im).convert('RGB')).copy()
    im[bd] = (255, 0, 0)
    Image.fromarray(im).save(dst)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('cmd', choices=['run', 'check', 'overlay'])
    p.add_argument('view', choices=list(VIEWS))
    p.add_argument('path', nargs='?')
    p.add_argument('--denoise', type=float, default=0.4)
    p.add_argument('--depth', type=float, default=0.6)
    p.add_argument('--canny', type=float, default=0.5)
    p.add_argument('--canny_lo', type=float, default=0.15)
    p.add_argument('--canny_hi', type=float, default=0.35)
    p.add_argument('--end', type=float, default=0.85)
    p.add_argument('--cfg', type=float, default=5.0)
    p.add_argument('--steps', type=int, default=30)
    p.add_argument('--seed', type=int, default=1001)
    p.add_argument('--tag', default='')
    p.add_argument('--outdir', default=HERE)
    p.add_argument('--depthdir', default=os.path.join(HERE, 'depth'))
    a = p.parse_args()
    if a.cmd == 'check':
        print(json.dumps(check(a.view, a.path)))
        return
    if a.cmd == 'overlay':
        overlay(a.view, a.path, a.path.replace('.png', '_overlay.png'))
        return
    init, size = compose(a.view)
    depth = Image.open(os.path.join(a.depthdir, VIEWS[a.view][3] + '.png')).convert('RGB').resize(init.size, Image.LANCZOS)
    key = f'cartpass_{a.view}{a.tag}'
    init_name = upload(init, key + '_init.png')
    depth_name = upload(depth, key + '_depth.png')
    wf = workflow(init_name, depth_name, a)
    img, dt = queue(wf)
    os.makedirs(a.outdir, exist_ok=True)
    cut, flat = finalize(a.view, img, size)
    base = os.path.join(a.outdir, a.view + a.tag)
    cut.save(base + '.png')
    flat.save(base + '_flat.png')
    with open(base + '_workflow.json', 'w') as f:
        json.dump(wf, f, indent=1)
    res = check(a.view, base + '.png')
    print(json.dumps(dict(view=a.view, tag=a.tag, seconds=round(dt, 1), denoise=a.denoise, depth=a.depth,
                          canny=a.canny, seed=a.seed, cfg=a.cfg, steps=a.steps, end=a.end, **res)))


if __name__ == '__main__':
    main()
