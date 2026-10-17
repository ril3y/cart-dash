"""Studio product renders + per-part masks of cart.blend.

Run:  Blender -b -P render_views.py -- [views...] [--samples N] [--scale 0.5] [--out DIR] [--quick]
      views: front front34 side side_xray top top_open   (default: all)
      --out DIR   write somewhere else (iteration previews); --quick skips masks and shadows
      --depth     also write depth/<view>.png (near = white, background black; glass ignored),
                  the ControlNet depth guide for the ComfyUI pass (art/comfy_pass)
Outputs (art/blender/out/):
  <view>.png                      beauty, RGBA, transparent background
  <view>_lights_on.png            front / front34 only: headlights on + tight bloom
  <view>_shadow.png               soft contact shadow only (black + alpha), composite under the beauty
  masks/<view>/<group>.png        8-bit greyscale coverage per part group
Mask groups come from each material's 'mask' custom property (see build_cart.py):
  body_paint roof seats wheels frame_trim glass headlights taillights pack
"""
import json
import math
import os
import sys
import time

import bpy
import numpy as np
import OpenImageIO as oiio
from mathutils import Vector

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, 'out')

argv = sys.argv[sys.argv.index('--') + 1:] if '--' in sys.argv else []
SAMPLES, SCALE, VIEWS, QUICK, DEPTH = 160, 1.0, [], False, False
i = 0
while i < len(argv):
    if argv[i] == '--samples':
        SAMPLES = int(argv[i + 1]); i += 2
    elif argv[i] == '--scale':
        SCALE = float(argv[i + 1]); i += 2
    elif argv[i] == '--out':
        OUT = os.path.abspath(argv[i + 1]); i += 2
    elif argv[i] == '--quick':
        QUICK = True; i += 1
    elif argv[i] == '--depth':
        DEPTH = True; i += 1
    else:
        VIEWS.append(argv[i]); i += 1
TMP = os.path.join(OUT, '.tmp')
os.makedirs(os.path.join(OUT, 'masks'), exist_ok=True)
os.makedirs(TMP, exist_ok=True)
ALL = ['front', 'front34', 'side', 'side_xray', 'top', 'top_open']
VIEWS = VIEWS or ALL

bpy.ops.wm.open_mainfile(filepath=os.path.join(HERE, 'cart.blend'))
scene = bpy.context.scene
vl = scene.view_layers[0]

# ---------------------------------------------------------------- engine
scene.render.engine = 'CYCLES'
prefs = bpy.context.preferences.addons['cycles'].preferences
prefs.compute_device_type = 'METAL'
prefs.get_devices()
for d in prefs.devices:
    d.use = True
scene.cycles.device = 'GPU'
scene.cycles.samples = SAMPLES
scene.cycles.use_adaptive_sampling = True
scene.cycles.adaptive_threshold = 0.01
scene.cycles.use_denoising = True
scene.cycles.denoiser = 'OPENIMAGEDENOISE'
scene.cycles.max_bounces = 10
scene.cycles.transparent_max_bounces = 16
scene.render.film_transparent = True
scene.cycles.film_transparent_glass = True
scene.render.image_settings.file_format = 'PNG'
scene.render.image_settings.color_mode = 'RGBA'
scene.render.image_settings.color_depth = '8'
scene.view_settings.view_transform = 'AgX'
try:
    scene.view_settings.look = 'AgX - Medium High Contrast'
except TypeError:
    pass
scene.view_settings.exposure = 0.3

# ---------------------------------------------------------------- world + lights
world = bpy.data.worlds.new('studio')
scene.world = world
world.use_nodes = True
wn = world.node_tree.nodes
bg = wn['Background']
# vertical gradient: bright overhead, darker floor -> soft studio environment
tc = wn.new('ShaderNodeTexCoord')
sep = wn.new('ShaderNodeSeparateXYZ')
ramp = wn.new('ShaderNodeValToRGB')
ramp.color_ramp.elements[0].position = 0.35
ramp.color_ramp.elements[0].color = (0.18, 0.19, 0.20, 1)
ramp.color_ramp.elements[1].position = 0.75
ramp.color_ramp.elements[1].color = (0.95, 0.96, 0.98, 1)
mp = wn.new('ShaderNodeMapRange')
mp.inputs['From Min'].default_value = -1
mp.inputs['From Max'].default_value = 1
wl = world.node_tree.links
wl.new(tc.outputs['Generated'], sep.inputs[0])
wl.new(sep.outputs['Z'], mp.inputs['Value'])
wl.new(mp.outputs['Result'], ramp.inputs['Fac'])
wl.new(ramp.outputs['Color'], bg.inputs['Color'])
bg.inputs['Strength'].default_value = 0.3

rig = bpy.data.objects.new('light_rig', None)
scene.collection.objects.link(rig)


def area(name, loc, size, power, color=(1, 1, 1), shape='RECTANGLE', size_y=None):
    ld = bpy.data.lights.new(name, 'AREA')
    ld.energy = power
    ld.color = color
    ld.shape = shape
    ld.size = size
    ld.size_y = size_y or size
    ob = bpy.data.objects.new(name, ld)
    scene.collection.objects.link(ob)
    ob.parent = rig
    ob.location = loc
    d = Vector((0, 0, 1.0)) - Vector(loc)
    ob.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
    return ob


# rig is in "camera azimuth" space: +Y points at the camera
area('key', (-3.5, 4.5, 4.5), 3.5, 520, (1.0, 0.98, 0.95))
area('fill', (4.5, 3.5, 1.8), 4.0, 160, (0.95, 0.97, 1.0))
area('top', (0, 0, 6.0), 5.0, 380, size_y=6.0)
area('rim_l', (-4.0, -4.0, 3.0), 2.0, 500, (0.95, 0.97, 1.0))
area('rim_r', (4.0, -4.0, 3.0), 2.0, 500, (0.95, 0.97, 1.0))

# ---------------------------------------------------------------- AOV masks
GROUPS = sorted({m['mask'] for m in bpy.data.materials if 'mask' in m})
for g in GROUPS:
    a = vl.aovs.add()
    a.name = g
    a.type = 'VALUE'
for m in bpy.data.materials:
    if 'mask' not in m:
        continue
    n = m.node_tree.nodes.new('ShaderNodeOutputAOV')
    n.aov_name = m['mask']
    n.inputs['Value'].default_value = 1.0

# ---------------------------------------------------------------- shadow catcher
me = bpy.data.meshes.new('floor')
me.from_pydata([(-15, -15, 0), (15, -15, 0), (15, 15, 0), (-15, 15, 0)], [], [(0, 1, 2, 3)])
floor = bpy.data.objects.new('floor', me)
scene.collection.objects.link(floor)
floor.is_shadow_catcher = True
floor.hide_render = True

CART = [o for o in scene.objects if o.type in {'MESH', 'CURVE'} and o.name != 'floor'
        and not any(c.name == 'cutters' for c in o.users_collection)]
PACK = bpy.data.objects['pack']
ROOF = bpy.data.objects['roof']
GLASS = [o for o in CART if o.active_material and o.active_material.name == 'glass']


def bounds(objs):
    dg = bpy.context.evaluated_depsgraph_get()
    pts = []
    for o in objs:
        if o.hide_render:
            continue
        ev = o.evaluated_get(dg)
        pts += [ev.matrix_world @ Vector(c) for c in ev.bound_box]
    return pts


# ---------------------------------------------------------------- camera
cam_data = bpy.data.cameras.new('cam')
cam = bpy.data.objects.new('cam', cam_data)
scene.collection.objects.link(cam)
scene.camera = cam
cam_data.sensor_width = 36


def setup_view(view):
    """Returns (resolution, rig azimuth). Positions + frames the camera."""
    V = dict(
        front=dict(res=(1280, 1600), ortho=False, lens=85, az=0.0, el=3.0, tz=1.06),
        front34=dict(res=(1600, 1280), ortho=False, lens=70, az=35.0, el=10.0, tz=1.0),
        side=dict(res=(1600, 1000), ortho=True, az=-90.0, el=0.0, tz=1.06),
        side_xray=dict(res=(1600, 1000), ortho=True, az=-90.0, el=0.0, tz=1.06),
        top=dict(res=(900, 1600), ortho=True, az=0.0, el=90.0, tz=0.0),
        top_open=dict(res=(900, 1600), ortho=True, az=0.0, el=90.0, tz=0.0),
    )[view]
    scene.render.resolution_x = int(V['res'][0] * SCALE)
    scene.render.resolution_y = int(V['res'][1] * SCALE)
    scene.render.resolution_percentage = 100
    az, el = math.radians(V['az']), math.radians(V['el'])
    # direction from target to camera; az measured from +Y towards +X
    d = Vector((math.sin(az) * math.cos(el), math.cos(az) * math.cos(el), math.sin(el)))
    if view.startswith('top'):
        d = Vector((0, 0, 1))
    target = Vector((0, 0, V['tz']))
    cam_data.type = 'ORTHO' if V['ortho'] else 'PERSP'
    if not V['ortho']:
        cam_data.lens = V['lens']
    up = 'Y'
    cam.rotation_euler = (-d).to_track_quat('-Z', up).to_euler()
    if view.startswith('top'):
        cam.rotation_euler = (0, 0, 0)
    pts = bounds(CART)
    bpy.context.view_layer.update()
    dg = bpy.context.evaluated_depsgraph_get()
    margin = 1.10
    if V['ortho']:
        # explicit ortho fit in camera axes (camera_fit_coords is unreliable right after a type switch)
        bpy.context.view_layer.update()
        R = cam.matrix_world.to_3x3()
        rx, ry = R.col[0], R.col[1]
        xs, ys = [p.dot(rx) for p in pts], [p.dot(ry) for p in pts]
        cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
        w, h = max(xs) - min(xs), max(ys) - min(ys)
        aspect = scene.render.resolution_x / scene.render.resolution_y
        cam_data.ortho_scale = (max(w, h * aspect) if aspect >= 1 else max(h, w / aspect)) * margin
        cam_data.sensor_fit = 'AUTO'
        cam.location = rx * cx + ry * cy + d * 20
    else:
        cam.location = target + d * 12
        bpy.context.view_layer.update()
        loc, _ = cam.camera_fit_coords(dg, [c for p in pts for c in p])
        # keep the fitted centre line but back off for margin
        cam.location = loc + d * ((loc - target).length * (margin - 1.0))
    rig.rotation_euler = (0, 0, -az) if not view.startswith('top') else (0, 0, 0)
    cam_data.clip_end = 100
    return V


# ---------------------------------------------------------------- material modes
def set_emission(on):
    for name, s in (('headlights', 0.0), ('headlight_led', 40.0), ('taillights', 3.0)):
        p = bpy.data.materials[name].node_tree.nodes['Principled BSDF']
        p.inputs['Emission Strength'].default_value = s if on else 0.0


GHOST = {'body_paint': 0.12, 'roof': 0.08, 'seats_white': 0.10, 'seats_black': 0.10, 'glass': 0.03,
         'trim': 0.18, 'tyres': 0.22, 'wheels': 0.25, 'wheel_well': 0.15, 'headlights': 0.2, 'headlight_led': 0.2, 'taillights': 0.25}


def set_xray(on):
    for name, alpha in GHOST.items():
        m = bpy.data.materials[name]
        nt = m.node_tree
        out = next(n for n in nt.nodes if n.type == 'OUTPUT_MATERIAL')
        p = nt.nodes['Principled BSDF']
        mix = nt.nodes.get('xray_mix')
        if on and not mix:
            tr = nt.nodes.new('ShaderNodeBsdfTransparent'); tr.name = 'xray_tr'
            mix = nt.nodes.new('ShaderNodeMixShader'); mix.name = 'xray_mix'
            mix.inputs['Fac'].default_value = alpha
            nt.links.new(tr.outputs[0], mix.inputs[1])
            nt.links.new(p.outputs[0], mix.inputs[2])
            nt.links.new(mix.outputs[0], out.inputs['Surface'])
        elif not on and mix:
            nt.links.new(p.outputs[0], out.inputs['Surface'])
            nt.nodes.remove(nt.nodes['xray_tr'])
            nt.nodes.remove(mix)
    PACK.hide_render = not on
    pm = bpy.data.materials['pack'].node_tree.nodes['Principled BSDF']
    pm.inputs['Emission Color'].default_value = (0.1, 0.7, 0.8, 1)
    pm.inputs['Emission Strength'].default_value = 0.6 if on else 0.0


# ---------------------------------------------------------------- render + extract
def render(path_png, exr=None):
    """Render once; write the beauty PNG and (optionally) a multilayer EXR with all passes."""
    t0 = time.time()
    s = scene.render.image_settings
    if exr:
        s.media_type = 'MULTI_LAYER_IMAGE'
        s.file_format = 'OPEN_EXR_MULTILAYER'
        s.color_depth = '16'
        s.exr_codec = 'ZIP'
        scene.render.filepath = exr
        bpy.ops.render.render(write_still=True)
        s.media_type = 'IMAGE'
        s.file_format = 'PNG'
        s.color_depth = '8'
        s.color_mode = 'RGBA'
    else:
        bpy.ops.render.render()
    bpy.data.images['Render Result'].save_render(path_png)
    return time.time() - t0


def extract_masks(exr, view, groups=None):
    """Blender writes one EXR part per pass: 'ViewLayer.<aov>.X'."""
    inp = oiio.ImageInput.open(exr)
    layers, k = {}, 0
    while inp.seek_subimage(k, 0):
        sp = inp.spec()
        for ci, n in enumerate(sp.channelnames):
            parts = n.split('.')
            if len(parts) >= 3 and parts[-2] in GROUPS:
                layers[parts[-2]] = inp.read_image(k, 0, ci, ci + 1, 'float')[:, :, 0]
        k += 1
    inp.close()
    d = os.path.join(OUT, 'masks', view)
    os.makedirs(d, exist_ok=True)
    for g in (groups or GROUPS):
        if g not in layers:
            print('mask channel missing', g)
            continue
        m = np.clip(layers[g], 0, 1)
        if m.max() <= 0:
            continue
        p = os.path.join(d, g + '.png')
        o = oiio.ImageOutput.create(p)
        o.open(p, oiio.ImageSpec(m.shape[1], m.shape[0], 1, 'uint8'))
        o.write_image((m * 255 + 0.5).astype(np.uint8)[:, :, None])
        o.close()


def write_depth(exr, view):
    """Depth guide from the glass-free pass: 8-bit, near objects white, background 0."""
    inp = oiio.ImageInput.open(exr)
    z, k = None, 0
    while inp.seek_subimage(k, 0):
        for ci, n in enumerate(inp.spec().channelnames):
            if n.split('.')[-2:-1] == ['Depth']:
                z = inp.read_image(k, 0, ci, ci + 1, 'float')[:, :, 0]
        k += 1
    inp.close()
    fg = z < 1e5
    lo, hi = np.percentile(z[fg], 0.5), np.percentile(z[fg], 99.5)
    d = np.where(fg, 1.0 - 0.85 * np.clip((z - lo) / max(hi - lo, 1e-6), 0, 1), 0.0)
    os.makedirs(os.path.join(OUT, 'depth'), exist_ok=True)
    p = os.path.join(OUT, 'depth', view + '.png')
    o = oiio.ImageOutput.create(p)
    o.open(p, oiio.ImageSpec(d.shape[1], d.shape[0], 1, 'uint8'))
    o.write_image((d * 255 + 0.5).astype(np.uint8)[:, :, None])
    o.close()


def read_png(p):
    i = oiio.ImageInput.open(p)
    a = i.read_image(0, 0, 0, 4, 'float')
    i.close()
    return a


def write_png(p, a):
    o = oiio.ImageOutput.create(p)
    o.open(p, oiio.ImageSpec(a.shape[1], a.shape[0], 4, 'uint8'))
    o.write_image((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))
    o.close()


def blur(img, sigma):
    """Separable gaussian via FFT-free cumulative box approximation (3 passes)."""
    r = max(1, int(sigma * 0.9))
    out = img.astype(np.float32)
    for _ in range(3):
        for ax in (0, 1):
            pad = [(0, 0)] * out.ndim
            pad[ax] = (r + 1, r)
            c = np.cumsum(np.pad(out, pad, mode='constant'), axis=ax)
            hi = np.take(c, np.arange(2 * r + 1, c.shape[ax]), axis=ax)
            lo = np.take(c, np.arange(0, c.shape[ax] - 2 * r - 1), axis=ax)
            out = (hi - lo) / (2 * r + 1)
    return out


def read_emission(exr):
    """Emission pass (linear RGB) from the multilayer EXR, or None."""
    inp = oiio.ImageInput.open(exr)
    out, k = None, 0
    while inp.seek_subimage(k, 0):
        sp = inp.spec()
        idx = [ci for ci, n in enumerate(sp.channelnames) if n.split('.')[-2:-1] in (['Emit'], ['Emission'])]
        if len(idx) >= 3:
            out = inp.read_image(k, 0, idx[0], idx[0] + 3, 'float')
        k += 1
    inp.close()
    return out


def add_glow(png_on, emit):
    """Post bloom around the emitting LED strips / projectors (premultiplied add).

    The bloom source is Cycles' emission pass, so only light-emitting pixels glow
    (not white paint or chrome highlights). The glow stays tight: on a transparent
    background any glow outside the silhouette becomes a floating translucent shape,
    which is what produced the cream blob in round 4 (beam cones + 40 px bloom)."""
    a = read_png(png_on)
    H, W = a.shape[:2]
    rgb = a[:, :, :3] * a[:, :, 3:4]
    alpha = a[:, :, 3].copy()
    src = np.clip(emit.mean(axis=2) / 4.0, 0, 1)
    s = W / 1600.0
    glow = blur(src, 2 * s) * 0.7 + blur(src, 6 * s) * 0.5 + blur(src, 16 * s) * 0.3
    glow = np.clip(glow, 0, 1)
    col = np.array([1.0, 0.98, 0.94], np.float32)
    rgb = rgb + glow[:, :, None] * col
    # outside the silhouette only the core of the halo is kept (no wide haze in the alpha)
    alpha = np.clip(alpha + np.clip(glow * 1.5 - 0.06, 0, 1) * (1 - alpha), 0, 1)
    out = np.zeros_like(a)
    keep = alpha > 0.5 / 255
    out[:, :, :3] = np.where(keep[:, :, None], np.clip(rgb / np.maximum(alpha[:, :, None], 1e-4), 0, 1), 0)
    out[:, :, 3] = np.where(keep, alpha, 0)
    write_png(png_on, out)


vl.use_pass_emit = True
vl.use_pass_z = True
TIMES = {}
for view in VIEWS:
    setup_view(view)
    set_xray(view == 'side_xray')
    ROOF.hide_render = view == 'top_open'      # roof off: seats / bay visible for fault overlays
    set_emission(False)
    base = os.path.join(OUT, view + ('_lights_off' if view in ('front', 'front34') else '') + '.png')
    exr = os.path.join(TMP, view + '.exr')
    TIMES[view] = round(render(base, None if QUICK else exr), 1)
    if not QUICK:
        extract_masks(exr, view, ['glass'])
        # masks: AOVs only record the first surface hit, so re-render quickly with the
        # glass invisible to camera rays -> seats / wheel etc. masks behind the windshield
        for o in GLASS:
            o.visible_camera = False
        scene.cycles.samples, scene.cycles.use_denoising = 24, False
        t0 = time.time()
        render(os.path.join(TMP, view + '_noglass.png'), os.path.join(TMP, view + '_noglass.exr'))
        TIMES[view + '_masks'] = round(time.time() - t0, 1)
        extract_masks(os.path.join(TMP, view + '_noglass.exr'), view, [g for g in GROUPS if g != 'glass'])
        if DEPTH:
            write_depth(os.path.join(TMP, view + '_noglass.exr'), view)
        for o in GLASS:
            o.visible_camera = True
        scene.cycles.samples, scene.cycles.use_denoising = SAMPLES, True
    print(f'[{view}] beauty {TIMES[view]}s')
    if view in ('front', 'front34'):
        set_emission(True)
        on = os.path.join(OUT, view + '_lights_on.png')
        exr_on = os.path.join(TMP, view + '_on.exr')
        TIMES[view + '_lights_on'] = round(render(on, exr_on), 1)
        add_glow(on, read_emission(exr_on))
        set_emission(False)
    if view != 'side_xray' and not QUICK:
        # contact shadow only: cart invisible to camera, still casting
        floor.hide_render = False
        for o in CART:
            o.visible_camera = False
        sh = os.path.join(OUT, view + '_shadow.png')
        TIMES[view + '_shadow'] = round(render(sh), 1)
        for o in CART:
            o.visible_camera = True
        floor.hide_render = True
    set_xray(False)

tp = os.path.join(OUT, 'render_times.json')
try:
    prev = json.load(open(tp))
    if (prev.get('samples'), prev.get('scale')) == (SAMPLES, SCALE):
        TIMES = {**prev.get('seconds', {}), **TIMES}
except (OSError, ValueError):
    pass
with open(tp, 'w') as f:
    json.dump(dict(samples=SAMPLES, scale=SCALE, device='Apple M4 GPU (Metal)', seconds=TIMES, groups=GROUPS), f, indent=1)
print('TIMES', TIMES)

# EXR intermediates are only needed for mask extraction
import shutil
shutil.rmtree(TMP, ignore_errors=True)
