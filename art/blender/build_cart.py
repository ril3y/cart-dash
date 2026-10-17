"""Procedural model of the owner's 2023 Bintelli Beyond 6-passenger lifted cart.

Run:  Blender -b -P build_cart.py            -> writes cart.blend next to this file
Units: metres. Origin at ground centre, +Y forward, +Z up, +X = cart's right.
All dimensions live in the DIM table below (sources in README.md).
"""
import math
import os

import bpy
from mathutils import Matrix, Vector

HERE = os.path.dirname(os.path.abspath(__file__))

# --------------------------------------------------------------------------
# Dimensions (metres). See README.md for where each one comes from.
# --------------------------------------------------------------------------
DIM = dict(
    length=3.72,          # brush guard tip to rear footrest (12.2 ft listing)
    roof_top=2.12,        # ground to top of roof (6.9 ft listing ~2.10)
    roof_w=1.24,          # roof width (3.9 ft listing ~1.19 m is body/roof)
    wheelbase=2.50,       # estimated from photos / comparable 4+2 carts
    track=1.00,           # tyre centre to centre
    tyre_d=0.584,         # 23 in tyre
    tyre_w=0.254,         # 10 in section
    rim_d=0.356,          # 14 in wheel
    front_axle_y=1.24,
    floor_z=0.42,         # top of floor deck (lifted)
    body_hw=0.585,        # half-width of the white body
)
FA = DIM['front_axle_y']
RA = FA - DIM['wheelbase']          # -1.26
TR = DIM['tyre_d'] / 2              # 0.292
TX = DIM['track'] / 2               # 0.50

# --------------------------------------------------------------------------
# Scene reset
# --------------------------------------------------------------------------
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.unit_settings.system = 'METRIC'

COLL = {}


def coll(name):
    if name not in COLL:
        c = bpy.data.collections.new(name)
        scene.collection.children.link(c)
        COLL[name] = c
    return COLL[name]


# --------------------------------------------------------------------------
# Materials (one per recolourable part). Each material carries a custom
# property 'mask' naming the mask group render_views.py writes it into.
# --------------------------------------------------------------------------
MATS = {}


def principled(name, base, rough=0.4, metal=0.0, coat=0.0, mask=None, **extra):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    p = nt.nodes.get('Principled BSDF')
    p.inputs['Base Color'].default_value = (*base, 1.0)
    p.inputs['Roughness'].default_value = rough
    p.inputs['Metallic'].default_value = metal
    p.inputs['Coat Weight'].default_value = coat
    for k, v in extra.items():
        p.inputs[k].default_value = v
    m['mask'] = mask or name
    m.diffuse_color = (*base, 1.0)
    MATS[name] = m
    return m


principled('body_paint', (0.86, 0.86, 0.85), rough=0.22, coat=0.6, **{'Coat Roughness': 0.05})
principled('roof', (0.84, 0.84, 0.83), rough=0.35, coat=0.3)
principled('frame', (0.012, 0.012, 0.013), rough=0.30, coat=0.4, mask='frame_trim')
principled('trim', (0.014, 0.014, 0.015), rough=0.62, mask='frame_trim')
principled('seats_white', (0.82, 0.81, 0.78), rough=0.38, mask='seats', **{'Sheen Weight': 0.2})
principled('seats_black', (0.02, 0.02, 0.02), rough=0.36, mask='seats', **{'Sheen Weight': 0.2})
principled('glass', (0.92, 0.95, 0.96), rough=0.02, **{'Transmission Weight': 1.0, 'IOR': 1.49})
principled('wheels', (0.018, 0.018, 0.02), rough=0.22, coat=1.0, **{'Coat Roughness': 0.04})   # gloss black alloy
principled('tyres', (0.035, 0.035, 0.036), rough=0.9, mask='wheels')
principled('wheel_well', (0.0, 0.0, 0.0), rough=1.0, mask='wheels')
principled('headlights', (0.72, 0.74, 0.77), rough=0.12, metal=1.0, coat=1.0,
           **{'Emission Color': (1.0, 0.96, 0.88, 1.0), 'Emission Strength': 0.0})
principled('headlight_led', (0.9, 0.9, 0.9), rough=0.2, mask='headlights',
           **{'Emission Color': (0.85, 0.92, 1.0, 1.0), 'Emission Strength': 0.0})
principled('taillights', (0.55, 0.02, 0.02), rough=0.15, coat=0.8,
           **{'Emission Color': (1.0, 0.05, 0.03, 1.0), 'Emission Strength': 0.0})
principled('pack', (0.10, 0.55, 0.62), rough=0.45, coat=0.3)


# --------------------------------------------------------------------------
# Geometry helpers
# --------------------------------------------------------------------------
def link(obj, collection):
    coll(collection).objects.link(obj)
    return obj


def mesh_obj(name, verts, faces, mat, collection, smooth=True):
    me = bpy.data.meshes.new(name)
    me.from_pydata([tuple(v) for v in verts], [], faces)
    me.validate()
    if smooth:
        me.shade_smooth()
    me.materials.append(MATS[mat])
    ob = bpy.data.objects.new(name, me)
    return link(ob, collection)


def bevel(ob, width, segs=4, limit='ANGLE'):
    m = ob.modifiers.new('bevel', 'BEVEL')
    m.width = width
    m.segments = segs
    m.limit_method = limit
    m.harden_normals = False
    return m


def subsurf(ob, lv=2):
    m = ob.modifiers.new('subd', 'SUBSURF')
    m.levels = lv
    m.render_levels = lv
    return m


CUBE_F = [(0, 1, 2, 3), (4, 7, 6, 5), (0, 4, 5, 1), (1, 5, 6, 2), (2, 6, 7, 3), (3, 7, 4, 0)]


def rbox(name, center, size, mat, collection, bev=0.02, segs=4, rot=(0, 0, 0), parent=None):
    """Rounded box: cube + bevel. size is full extents."""
    sx, sy, sz = (s / 2 for s in size)
    v = [(-sx, -sy, -sz), (sx, -sy, -sz), (sx, sy, -sz), (-sx, sy, -sz),
         (-sx, -sy, sz), (sx, -sy, sz), (sx, sy, sz), (-sx, sy, sz)]
    ob = mesh_obj(name, v, CUBE_F, mat, collection)
    ob.location = center
    ob.rotation_euler = rot
    if parent:
        ob.parent = parent
    if bev > 0:
        bevel(ob, min(bev, min(size) / 2 - 1e-4), segs)
    return ob


def rloop(hw, zb, zt, rb, rt, crown=0.0, k=3, ridge=0.0, rx=None):
    """Closed rounded-rectangle loop in (x, z). Same point count for any args.
    Points k+2 and k+4 of the top (indices 2k+3, 2k+5) are the hood crease lines at +-rx."""
    pts = [(0.0, zb)]

    def arc(cx, cz, r, a0, a1):
        for i in range(k + 1):
            a = a0 + (a1 - a0) * i / k
            pts.append((cx + r * math.cos(a), cz + r * math.sin(a)))
    arc(hw - rb, zb + rb, rb, -math.pi / 2, 0)
    arc(hw - rt, zt - rt, rt, 0, math.pi / 2)
    rx = 0.42 * hw if rx is None else rx    # raised centre panel edge -> hood crease lines
    pts += [(rx, zt + crown * 0.7 + ridge), (0.0, zt + crown + ridge), (-rx, zt + crown * 0.7 + ridge)]
    arc(-hw + rt, zt - rt, rt, math.pi / 2, math.pi)
    arc(-hw + rb, zb + rb, rb, math.pi, 1.5 * math.pi)
    return pts


def loft(name, sections, mat, collection, subd=2):
    """sections: [(y, [(x, z), ...]), ...] all loops with equal point count."""
    n = len(sections[0][1])
    verts, faces = [], []
    for y, loop in sections:
        verts += [(x, y, z) for x, z in loop]
    for s in range(len(sections) - 1):
        a, b = s * n, (s + 1) * n
        for i in range(n):
            j = (i + 1) % n
            faces.append((a + i, a + j, b + j, b + i))
    faces.append(tuple(reversed(range(n))))
    last = (len(sections) - 1) * n
    faces.append(tuple(last + i for i in range(n)))
    ob = mesh_obj(name, verts, faces, mat, collection)
    # make normals point outward
    ob.data.flip_normals() if _signed_volume(ob.data) < 0 else None
    if subd:
        subsurf(ob, subd)
    return ob


def crease_lines(ob, n_sections, n, idx, value=1.0):
    """Subsurf crease on the lengthwise edges through loop point(s) idx of a loft."""
    me = ob.data
    at = me.attributes.get('crease_edge') or me.attributes.new('crease_edge', 'FLOAT', 'EDGE')
    want = set()
    for s in range(n_sections - 1):
        for i in idx:
            want.add(frozenset((s * n + i, (s + 1) * n + i)))
    for e in me.edges:
        if frozenset(e.vertices) in want:
            at.data[e.index].value = value


def _signed_volume(me):
    vol = 0.0
    for p in me.polygons:
        v = [me.vertices[i].co for i in p.vertices]
        for i in range(1, len(v) - 1):
            vol += v[0].dot(v[i].cross(v[i + 1]))
    return vol


def fillet(points, r, seg=6):
    """Round the interior corners of a polyline (quadratic Bezier per corner)."""
    P = [Vector(p) for p in points]
    out = [P[0]]
    for i in range(1, len(P) - 1):
        a, b, c = P[i - 1], P[i], P[i + 1]
        d1, d2 = (b - a), (c - b)
        t = min(r, d1.length * 0.49, d2.length * 0.49)
        p0 = b - d1.normalized() * t
        p2 = b + d2.normalized() * t
        for s in range(seg + 1):
            u = s / seg
            out.append((1 - u) ** 2 * p0 + 2 * (1 - u) * u * b + u ** 2 * p2)
    out.append(P[-1])
    return out


def tube(name, pts, radius, mat, collection, r_fillet=0.06, mirror_x=False):
    cu = bpy.data.curves.new(name, 'CURVE')
    cu.dimensions = '3D'
    cu.bevel_depth = radius
    cu.bevel_resolution = 4
    cu.use_fill_caps = True
    paths = [pts]
    if mirror_x:
        paths.append([(-p[0], p[1], p[2]) for p in pts])
    for path in paths:
        sp = cu.splines.new('POLY')
        fp = fillet(path, r_fillet) if r_fillet else [Vector(p) for p in path]
        sp.points.add(len(fp) - 1)
        for i, p in enumerate(fp):
            sp.points[i].co = (p.x, p.y, p.z, 1.0)
    cu.materials.append(MATS[mat])
    ob = bpy.data.objects.new(name, cu)
    return link(ob, collection)


def beam(name, p0, p1, w, d, mat, collection, bev=0.012):
    """Rectangular-section rounded beam from p0 to p1 (w along X-ish, d along the other)."""
    p0, p1 = Vector(p0), Vector(p1)
    L = (p1 - p0).length
    ob = rbox(name, (0, 0, 0), (w, d, L), mat, collection, bev=bev, segs=3)
    z = (p1 - p0).normalized()
    q = Vector((0, 0, 1)).rotation_difference(z)
    ob.rotation_mode = 'QUATERNION'
    ob.rotation_quaternion = q
    ob.location = (p0 + p1) / 2
    return ob


def mirror(ob):
    m = ob.modifiers.new('mirror', 'MIRROR')
    m.use_axis[0] = True
    m.mirror_object = None
    return m


def arch(name, cy, cz, r_in, r_out, x0, x1, a0, a1, mat, collection, n=40):
    """Wheel-arch flare: annular sector in the YZ plane, extruded x0..x1 (both sides)."""
    verts, faces = [], []
    for i in range(n + 1):
        a = a0 + (a1 - a0) * i / n
        cy_, sz = math.cos(a), math.sin(a)
        for r in (r_in, r_out):
            for x in (x0, x1):
                verts.append((x, cy + r * cy_, cz + r * sz))
    for i in range(n):
        b, c = i * 4, (i + 1) * 4
        # vertex order per ring: (rin,x0)=0 (rin,x1)=1 (rout,x0)=2 (rout,x1)=3
        faces += [(b + 0, b + 1, c + 1, c + 0), (b + 2, c + 2, c + 3, b + 3),
                  (b + 0, c + 0, c + 2, b + 2), (b + 1, b + 3, c + 3, c + 1)]
    faces += [(0, 2, 3, 1), (n * 4 + 0, n * 4 + 1, n * 4 + 3, n * 4 + 2)]
    ob = mesh_obj(name, verts, faces, mat, collection)
    if _signed_volume(ob.data) < 0:
        ob.data.flip_normals()
    bevel(ob, 0.012, 3)
    mirror(ob)
    return ob


def cylinder_x(name, cy, cz, r, x0, x1, mat, collection, n=48):
    verts, faces = [], []
    for x in (x0, x1):
        for i in range(n):
            a = 2 * math.pi * i / n
            verts.append((x, cy + r * math.cos(a), cz + r * math.sin(a)))
    for i in range(n):
        j = (i + 1) % n
        faces.append((i, j, n + j, n + i))
    faces.append(tuple(reversed(range(n))))
    faces.append(tuple(n + i for i in range(n)))
    ob = mesh_obj(name, verts, faces, mat, collection)
    if _signed_volume(ob.data) < 0:
        ob.data.flip_normals()
    return ob


def cut_arches(ob, cy, r, name):
    """Boolean-cut a wheel arch on both sides of ob."""
    c = cylinder_x(name, cy, TR, r, 0.30, 0.90, 'trim', 'cutters', n=64)
    mirror(c)
    c.display_type = 'WIRE'
    c.hide_render = True
    m = ob.modifiers.new('arch', 'BOOLEAN')
    m.operation = 'DIFFERENCE'
    m.object = c
    m.solver = 'EXACT'
    return c


# --------------------------------------------------------------------------
# Wheels: tyre carcass by revolution + slanted knobs, 14" black alloy
# --------------------------------------------------------------------------
def tyre_mesh(name, side):
    """23x10-14 all-terrain: rounded carcass + dense short blocks. side=+1 right, -1 left."""
    hw = DIM['tyre_w'] / 2
    r_out = TR - 0.010            # carcass crown; blocks add the rest
    r_bead = DIM['rim_d'] / 2 + 0.004
    prof = [(hw * 0.86, r_bead), (hw * 0.97, r_bead + 0.02), (hw * 1.00, r_bead + 0.05),
            (hw * 0.98, r_out - 0.030), (hw * 0.90, r_out - 0.010), (hw * 0.72, r_out - 0.002),
            (0.0, r_out),
            (-hw * 0.72, r_out - 0.002), (-hw * 0.90, r_out - 0.010), (-hw * 0.98, r_out - 0.030),
            (-hw * 1.00, r_bead + 0.05), (-hw * 0.97, r_bead + 0.02), (-hw * 0.86, r_bead)]
    N = 96
    verts, faces = [], []
    m = len(prof)
    for i in range(N):
        a = 2 * math.pi * i / N
        for x, r in prof:
            verts.append((x, r * math.cos(a), r * math.sin(a)))
    for i in range(N):
        j = (i + 1) % N
        for k in range(m - 1):
            faces.append((i * m + k, i * m + k + 1, j * m + k + 1, j * m + k))
        faces.append((i * m + m - 1, i * m, j * m, j * m + m - 1))

    def block(th0, th1, x0, x1, r0, r1):
        base = len(verts)
        for r in (r0, r1):
            inset = 0.12 * (th1 - th0) if r == r1 else 0.0
            dx = 0.08 * (x1 - x0) if r == r1 else 0.0
            for (th, x) in ((th0 + inset, x0 + dx), (th1 - inset, x0 + dx), (th1 - inset, x1 - dx), (th0 + inset, x1 - dx)):
                verts.append((x, r * math.cos(th), r * math.sin(th)))
        for f in CUBE_F:
            faces.append(tuple(base + i for i in f))

    K = 40
    pitch = 2 * math.pi / K
    for i in range(K):
        t = i * pitch
        # centre row
        block(t + pitch * 0.10, t + pitch * 0.55, -0.028, 0.028, r_out - 0.004, TR)
        # inner rows, staggered half a pitch
        block(t + pitch * 0.55, t + pitch * 0.98, 0.036, 0.088, r_out - 0.006, TR - 0.001)
        block(t + pitch * 0.55, t + pitch * 0.98, -0.088, -0.036, r_out - 0.006, TR - 0.001)
        # shoulder blocks wrapping onto the sidewall, alternating long/short
        ext = 0.0 if i % 2 else 0.012
        for sx in (1, -1):
            x_in, x_out = sorted((sx * 0.096, sx * (hw * 1.03 + ext * 0.3)))
            block(t + pitch * 0.12, t + pitch * 0.50, x_in, x_out, r_out - 0.030 - ext, TR - 0.007)
    verts = [(x * side, y, z) for x, y, z in verts]
    ob = mesh_obj(name, verts, faces, 'tyres', 'wheels')
    if _signed_volume(ob.data) < 0:
        ob.data.flip_normals()
    bevel(ob, 0.003, 2)
    return ob


def ring_x(name, r0, r1, x0, x1, mat, collection, n=64):
    verts, faces = [], []
    for i in range(n):
        a = 2 * math.pi * i / n
        for rr in (r0, r1):
            for x in (x0, x1):
                verts.append((x, rr * math.cos(a), rr * math.sin(a)))
    for i in range(n):
        b, c = i * 4, ((i + 1) % n) * 4
        faces += [(b + 0, b + 1, c + 1, c + 0), (b + 2, c + 2, c + 3, b + 3),
                  (b + 0, c + 0, c + 2, b + 2), (b + 1, b + 3, c + 3, c + 1)]
    ob = mesh_obj(name, verts, faces, mat, collection)
    if _signed_volume(ob.data) < 0:
        ob.data.flip_normals()
    return ob


def spoke(name, a0, a1, r0, r1, x0, x1, w0, w1, h, side):
    """Flat-faced spoke from (r0, a0, x0) at the hub to (r1, a1, x1) at the lip.
    w = tangential width (root, tip), h = axial depth. Face points outward (+side)."""
    def corner(r, a, x, w, dh):
        c = Vector((x, r * math.cos(a), r * math.sin(a)))
        t = Vector((0.0, -math.sin(a), math.cos(a)))
        return c + t * w, c - t * w, c - t * w + Vector((-dh, 0, 0)), c + t * w + Vector((-dh, 0, 0))
    a = corner(r0, a0, x0, w0 / 2, h)
    b = corner(r1, a1, x1, w1 / 2, h)
    verts = [(v.x * side, v.y, v.z) for v in a + b]
    faces = [(0, 1, 2, 3), (4, 7, 6, 5), (0, 4, 5, 1), (1, 5, 6, 2), (2, 6, 7, 3), (3, 7, 4, 0)]
    ob = mesh_obj(name, verts, faces, 'wheels', 'wheels')
    if _signed_volume(ob.data) < 0:
        ob.data.flip_normals()
    bevel(ob, 0.004, 2)
    return ob


def rim_parts(name, side):
    """14in gloss-black dish alloy: a wide stepped lip, 5 pairs of split spokes that join
    at a recessed hub and fan out to the lip (deep dish), lug nuts and a centre cap.
    Behind the spokes sits a pure-black dish so the windows read dark."""
    r = DIM['rim_d'] / 2
    S = side
    objs = [ring_x(name + '_barrel', r - 0.014, r - 0.004, -0.10 * S, 0.060 * S, 'wheels', 'wheels', n=72)]
    objs.append(cylinder_x(name + '_dish', 0, 0, r - 0.012, -0.075 * S, -0.045 * S, 'wheel_well', 'wheels', n=72))
    lip = ring_x(name + '_lip', r - 0.030, r + 0.006, 0.062 * S, 0.082 * S, 'wheels', 'wheels', n=96)
    bevel(lip, 0.006, 3)
    objs.append(lip)
    hub = cylinder_x(name + '_hub', 0, 0, 0.062, 0.010 * S, 0.046 * S, 'wheels', 'wheels', n=40)
    bevel(hub, 0.012, 3)
    objs.append(hub)
    cap = cylinder_x(name + '_cap', 0, 0, 0.034, 0.046 * S, 0.056 * S, 'wheels', 'wheels', n=32)
    bevel(cap, 0.006, 2)
    objs.append(cap)
    for i in range(5):
        a = 2 * math.pi * i / 5 + math.pi / 2
        # spokes: a pair per arm, joined at the hub, opening to a gap at the lip
        for k in (-1, 1):
            objs.append(spoke(f'{name}_spoke{i}{"ab"[k > 0]}', a + k * 0.20, a + k * 0.19,
                              0.052, r - 0.026, 0.040, 0.076, 0.036, 0.040, 0.030, S))
        # lug nut between the arms
        b = a + math.pi / 5
        nut = cylinder_x(f'{name}_nut{i}', 0.040 * math.cos(b), 0.040 * math.sin(b), 0.008,
                         0.040 * S, 0.054 * S, 'wheels', 'wheels', n=6)
        objs.append(nut)
    return objs


def wheel(name, x, y):
    side = 1 if x > 0 else -1
    root = bpy.data.objects.new(name, None)
    link(root, 'wheels')
    root.location = (x, y, TR)
    t = tyre_mesh(name + '_tyre', side)
    t.parent = root
    for o in rim_parts(name + '_rim', side):
        o.parent = root
    return root


# --------------------------------------------------------------------------
# Layout (Y stations, metres; +Y forward)
# --------------------------------------------------------------------------
HW = DIM['body_hw']
COWL_Y = 0.88               # rear edge of the front body / windshield base
NOSE_Y = 1.675
GY = 1.775                  # brush guard front tube (hugs the fascia)
SEAT_F, SEAT_M, SEAT_R = 0.22, -0.71, -1.46   # bench cushion centres (rear one faces back)
BOX_TOP = 0.82
ROOF_Z = DIM['roof_top'] - 0.17         # underside of the roof (thick moulded top)
ROOF_Y0, ROOF_Y1 = -1.70, 1.02
WS_BOT = (0.93, 1.05)       # windshield bottom (y, z); leans back ~15 deg
WS_TOP = (0.70, ROOF_Z - 0.01)

# --------------------------------------------------------------------------
# BODY (white panels)
# --------------------------------------------------------------------------
# front cowl / hood / front fenders, one lofted shell; high flat hood, near-vertical nose.
# Tight top radii and closely spaced stations near the nose keep the edges crisp under
# subsurf; the raised centre panel's edges are creased into the two hood lines, which
# converge from the windshield corners towards the grille.
FRONT_ST = [
    (COWL_Y, rloop(HW, 0.44, 1.05, 0.04, 0.05, 0.0, ridge=0.004, rx=0.40)),
    (1.05, rloop(HW + 0.005, 0.44, 1.035, 0.04, 0.055, 0.010, ridge=0.012, rx=0.375)),
    (1.30, rloop(HW + 0.005, 0.46, 1.005, 0.04, 0.06, 0.018, ridge=0.016, rx=0.33)),
    (1.50, rloop(HW, 0.50, 0.978, 0.04, 0.065, 0.020, ridge=0.016, rx=0.29)),
    (1.60, rloop(HW - 0.015, 0.53, 0.960, 0.04, 0.065, 0.018, ridge=0.014, rx=0.262)),
    (1.645, rloop(HW - 0.04, 0.555, 0.938, 0.04, 0.06, 0.015, ridge=0.011, rx=0.245)),
    (1.665, rloop(HW - 0.07, 0.575, 0.905, 0.035, 0.05, 0.010, ridge=0.006, rx=0.23)),
    (NOSE_Y, rloop(HW - 0.10, 0.595, 0.875, 0.03, 0.04, 0.006, ridge=0.002, rx=0.22)),
]
front = loft('body_front', FRONT_ST, 'body_paint', 'body')
crease_lines(front, len(FRONT_ST), len(FRONT_ST[0][1]), (9, 11), 0.85)
cut_arches(front, FA, 0.375, 'cut_front_arch')


def hood_pinstripes():
    """Thin black pinstripe on each hood crease, ray-cast down onto the evaluated hood."""
    from mathutils.bvhtree import BVHTree
    tree = BVHTree.FromObject(front, bpy.context.evaluated_depsgraph_get())
    ys = [y for y, _ in FRONT_ST]
    rxs = [loop[9][0] for _, loop in FRONT_ST]
    for s in (-1, 1):
        pts = []
        for i in range(25):
            y = COWL_Y + 0.06 + (NOSE_Y - 0.012 - COWL_Y - 0.06) * i / 24
            j = max(k for k in range(len(ys) - 1) if ys[k] <= y)
            t = (y - ys[j]) / (ys[j + 1] - ys[j])
            x = s * (rxs[j] + (rxs[j + 1] - rxs[j]) * t)
            hit, nrm, _, _ = tree.ray_cast(Vector((x, y, 2.0)), Vector((0, 0, -1)), 3.0)
            if hit is not None:
                pts.append(tuple(hit + nrm.normalized() * 0.0015))
        tube(f'hood_pinstripe_{"LR"[s > 0]}', pts, 0.0035, 'trim', 'trim', r_fillet=0)


hood_pinstripes()

# seat pedestals: front bench box and the battery box under the middle bench
rbox('box_front_seat', (0, SEAT_F, (BOX_TOP + 0.42) / 2), (2 * HW - 0.03, 0.56, BOX_TOP - 0.42), 'body_paint', 'body', bev=0.035)
rbox('box_battery', (0, SEAT_M, (BOX_TOP + 0.42) / 2), (2 * HW - 0.03, 0.54, BOX_TOP - 0.42), 'body_paint', 'body', bev=0.035)

# rear quarter body around the rear wheels, carrying the rear-facing seat
rear = loft('body_rear', [
    (-0.975, rloop(HW, 0.42, 0.86, 0.04, 0.05, 0.0)),
    (-1.30, rloop(HW + 0.005, 0.42, 0.865, 0.04, 0.06, 0.0)),
    (-1.58, rloop(HW, 0.44, 0.855, 0.05, 0.07, 0.0)),
    (-1.68, rloop(HW - 0.04, 0.48, 0.83, 0.05, 0.06, 0.0)),
], 'body_paint', 'body')
cut_arches(rear, RA, 0.37, 'cut_rear_arch')

# --------------------------------------------------------------------------
# TRIM (black plastics)
# --------------------------------------------------------------------------
rbox('floor_deck', (0, -0.40, DIM['floor_z'] - 0.03), (1.10, 2.60, 0.06), 'trim', 'trim', bev=0.01)
rk = rbox('rocker', (HW - 0.005, -0.05, 0.42), (0.075, 1.86, 0.18), 'trim', 'trim', bev=0.03)
mirror(rk)
# front fascia / lower bumper cover: wraps round the nose corners into the flares,
# flat top shelf under the white nose, slight forward lip at the bottom
loft('front_fascia', [
    (1.44, rloop(HW + 0.02, 0.42, 0.66, 0.03, 0.03, 0.0, ridge=0.0, rx=0.3)),
    (1.58, rloop(HW + 0.015, 0.42, 0.665, 0.03, 0.035, 0.0, ridge=0.0, rx=0.3)),
    (1.665, rloop(HW - 0.03, 0.425, 0.665, 0.035, 0.04, 0.0, ridge=0.0, rx=0.3)),
    (1.705, rloop(HW - 0.075, 0.43, 0.655, 0.035, 0.035, 0.0, ridge=0.0, rx=0.3)),
    (1.725, rloop(HW - 0.11, 0.44, 0.64, 0.03, 0.03, 0.0, ridge=0.0, rx=0.3)),
], 'trim', 'trim', subd=2)
# fender flares
arch('flare_front', FA, TR, 0.365, 0.415, HW - 0.03, HW + 0.04, 0.05, math.pi - 0.05, 'trim', 'trim')
arch('flare_rear', RA, TR, 0.36, 0.41, HW - 0.03, HW + 0.04, 0.05, math.pi - 0.05, 'trim', 'trim')
# black kick panel continuing the A-pillar down behind the front wheel
for s in (-1, 1):
    beam(f'kick_{"LR"[s > 0]}', (s * (HW - 0.005), COWL_Y + 0.02, 0.43), (s * (HW - 0.005), COWL_Y + 0.07, 1.0),
         0.05, 0.10, 'trim', 'trim', bev=0.02)
# dash under the windshield
rbox('dash', (0, COWL_Y - 0.03, 0.97), (1.06, 0.14, 0.18), 'trim', 'trim', bev=0.04)
# rear bumper
rbox('rear_bumper', (0, -1.68, 0.46), (1.08, 0.12, 0.12), 'trim', 'trim', bev=0.04)
# footrest platform (rear-facing seat)
rbox('footrest', (0, -1.80, 0.55), (1.02, 0.34, 0.04), 'trim', 'trim', bev=0.012)


def ws_y(z):
    """Y of the windshield / front post line at height z."""
    t = (z - WS_BOT[1]) / (WS_TOP[1] - WS_BOT[1])
    return WS_BOT[0] + (WS_TOP[0] - WS_BOT[0]) * t


# side mirrors on the front posts
for s in (-1, 1):
    y = ws_y(1.30) + 0.03
    rbox(f'mirror_{"LR"[s > 0]}', (s * 0.71, y, 1.30), (0.05, 0.15, 0.19), 'trim', 'trim', bev=0.03)
    beam(f'mirror_arm_{"LR"[s > 0]}', (s * 0.57, y, 1.27), (s * 0.69, y, 1.29), 0.025, 0.025, 'frame', 'frame', bev=0.008)
rbox('mirror_center', (0, ws_y(1.90) - 0.06, 1.89), (0.24, 0.04, 0.07), 'trim', 'trim', bev=0.02)

# --------------------------------------------------------------------------
# FRAME (black structure, posts, guard, grab bars)
# --------------------------------------------------------------------------
for s in (-1, 1):
    beam(f'post_front_{"LR"[s > 0]}', (s * 0.555, ws_y(0.92) + 0.03, 0.92), (s * 0.555, WS_TOP[0] + 0.02, ROOF_Z + 0.02),
         0.05, 0.065, 'frame', 'frame')
# mid posts: from the floor behind the front bench, dogleg outward under the roof
tube('post_mid', [(0.55, -0.25, 0.42), (0.55, -0.25, 1.50), (0.57, -0.30, 1.72), (0.57, -0.31, ROOF_Z + 0.02)],
     0.022, 'frame', 'frame', r_fillet=0.12, mirror_x=True)
# rear posts between the back-to-back benches
tube('post_rear', [(0.555, -1.11, 0.84), (0.555, -1.11, 1.50), (0.57, -1.16, 1.72), (0.57, -1.17, ROOF_Z + 0.02)],
     0.022, 'frame', 'frame', r_fillet=0.12, mirror_x=True)
# roof rails and cross bars
tube('roof_rail', [(0.56, WS_TOP[0] + 0.02, ROOF_Z + 0.01), (0.56, -1.60, ROOF_Z + 0.01)], 0.02, 'frame', 'frame', mirror_x=True)
for y in (WS_TOP[0] + 0.02, -0.31, -1.17, -1.60):
    tube(f'roof_cross_{y:+.2f}', [(-0.56, y, ROOF_Z + 0.01), (0.56, y, ROOF_Z + 0.01)], 0.017, 'frame', 'frame', r_fillet=0)
# windshield frame bar along the bottom
beam('ws_frame_bottom', (-0.53, WS_BOT[0], WS_BOT[1] - 0.01), (0.53, WS_BOT[0], WS_BOT[1] - 0.01), 0.04, 0.035, 'frame', 'frame')
# brush guard: tube hoop hugging the black bumper, wrapping back into the flares
tube('guard_top', [(-0.60, 1.50, 0.69), (-0.57, GY, 0.69), (0.57, GY, 0.69), (0.60, 1.50, 0.69)],
     0.021, 'frame', 'frame', r_fillet=0.11)
tube('guard_low', [(-0.47, 1.68, 0.46), (-0.45, GY - 0.005, 0.46), (0.45, GY - 0.005, 0.46), (0.47, 1.68, 0.46)],
     0.021, 'frame', 'frame', r_fillet=0.08)
tube('guard_upright', [(0.36, GY - 0.003, 0.46), (0.36, GY, 0.69)], 0.019, 'frame', 'frame', r_fillet=0, mirror_x=True)
# hip restraints / armrests on the outer rear corners of the forward benches
for yc, nm in ((SEAT_F, 'front'), (SEAT_M, 'mid')):
    tube(f'armrest_{nm}', [(0.585, yc - 0.20, 0.97), (0.60, yc - 0.17, 1.13), (0.60, yc + 0.08, 1.13), (0.585, yc + 0.20, 0.99)],
         0.017, 'frame', 'frame', r_fillet=0.07, mirror_x=True)
# rear seat grab bars (armrests at the sides of the rear-facing seat)
tube('grab_rear', [(0.585, SEAT_R + 0.24, 1.0), (0.60, SEAT_R + 0.22, 1.17), (0.60, SEAT_R - 0.16, 1.17), (0.585, SEAT_R - 0.22, 1.0)],
     0.018, 'frame', 'frame', r_fillet=0.07, mirror_x=True)
# footrest hangers
tube('footrest_arm', [(0.50, -1.64, 0.86), (0.50, -1.70, 0.68), (0.50, -1.95, 0.57)], 0.016, 'frame', 'frame',
     r_fillet=0.05, mirror_x=True)
# steering column + wheel
col_a, col_b = Vector((-0.28, COWL_Y - 0.06, 0.98)), Vector((-0.28, COWL_Y - 0.28, 1.20))
tube('steering_column', [tuple(col_a), tuple(col_b)], 0.025, 'frame', 'frame', r_fillet=0)
bpy.ops.mesh.primitive_torus_add(major_radius=0.175, minor_radius=0.02, major_segments=48, minor_segments=12)
sw = bpy.context.active_object
sw.name = 'steering_wheel'
for c in sw.users_collection:
    c.objects.unlink(sw)
link(sw, 'frame')
sw.data.materials.append(MATS['frame'])
sw.data.shade_smooth()
sw.rotation_mode = 'QUATERNION'
sw.rotation_quaternion = Vector((0, 0, 1)).rotation_difference((col_b - col_a).normalized())
sw.location = col_b
tube('steering_spoke', [tuple(col_b + Vector((-0.17, 0, 0))), tuple(col_b + Vector((0.17, 0, 0)))], 0.014, 'frame', 'frame', r_fillet=0)
# chassis / lifted suspension (visible under the body)
for s in (-1, 1):
    beam(f'rail_{"LR"[s > 0]}', (s * 0.30, -1.60, 0.33), (s * 0.30, 1.55, 0.33), 0.07, 0.10, 'frame', 'frame', bev=0.01)
    tube(f'shock_front_{"LR"[s > 0]}', [(s * 0.34, FA - 0.05, TR), (s * 0.30, FA - 0.14, 0.58)], 0.025, 'frame', 'frame', r_fillet=0)
    tube(f'shock_rear_{"LR"[s > 0]}', [(s * 0.34, RA + 0.05, TR), (s * 0.30, RA + 0.12, 0.60)], 0.025, 'frame', 'frame', r_fillet=0)
beam('axle_front', (-0.40, FA, TR), (0.40, FA, TR), 0.07, 0.07, 'frame', 'frame')
beam('axle_rear', (-0.40, RA, TR), (0.40, RA, TR), 0.09, 0.09, 'frame', 'frame')
rbox('diff', (0.08, RA + 0.06, TR), (0.26, 0.24, 0.22), 'frame', 'frame', bev=0.04)

# --------------------------------------------------------------------------
# GLASS: folding windshield, leaning back ~15 degrees
# --------------------------------------------------------------------------
me_v = [(-0.53, WS_BOT[0], WS_BOT[1]), (0.53, WS_BOT[0], WS_BOT[1]), (0.53, WS_TOP[0], WS_TOP[1]), (-0.53, WS_TOP[0], WS_TOP[1])]
ws = mesh_obj('windshield', me_v, [(0, 1, 2, 3)], 'glass', 'glass', smooth=False)
so = ws.modifiers.new('solidify', 'SOLIDIFY')
so.thickness = 0.008
for nm, a, b in (('ws_frame_l', (-0.535, WS_BOT[0], WS_BOT[1]), (-0.535, WS_TOP[0], WS_TOP[1])),
                 ('ws_frame_r', (0.535, WS_BOT[0], WS_BOT[1]), (0.535, WS_TOP[0], WS_TOP[1])),
                 ('ws_frame_t', (-0.535, WS_TOP[0], WS_TOP[1]), (0.535, WS_TOP[0], WS_TOP[1]))):
    tube(nm, [a, b], 0.012, 'frame', 'frame', r_fillet=0)

# --------------------------------------------------------------------------
# ROOF (thick moulded top)
# --------------------------------------------------------------------------
RW = DIM['roof_w'] / 2
RT = DIM['roof_top']
roof = loft('roof', [
    (ROOF_Y0, rloop(RW - 0.03, ROOF_Z + 0.01, RT - 0.015, 0.03, 0.06, 0.01)),
    (ROOF_Y0 + 0.06, rloop(RW, ROOF_Z, RT - 0.015, 0.025, 0.05, 0.03)),
    ((ROOF_Y0 + ROOF_Y1) / 2, rloop(RW, ROOF_Z, RT - 0.01, 0.025, 0.05, 0.035)),
    (ROOF_Y1 - 0.06, rloop(RW, ROOF_Z, RT - 0.015, 0.025, 0.05, 0.03)),
    (ROOF_Y1, rloop(RW - 0.03, ROOF_Z + 0.01, RT - 0.015, 0.03, 0.06, 0.01)),
], 'roof', 'body')


# --------------------------------------------------------------------------
# SEATS (white with black stripes and black sides)
# --------------------------------------------------------------------------
def bench(name, y, facing, z_base, back_h=0.60, tilt=0.12):
    """Black pleated bench with thin white piping (stripes): five pleats across the
    cushion, four vertical pleats per backrest half, white piping cords between them."""
    root = bpy.data.objects.new(name, None)
    link(root, 'seats')
    root.location = (0, y, z_base)
    root.rotation_euler = (0, 0, 0 if facing > 0 else math.pi)
    W, D, T = 2 * HW - 0.02, 0.50, 0.16
    rbox(name + '_base', (0, 0.0, -0.03), (W - 0.04, D - 0.04, 0.06), 'seats_black', 'seats', bev=0.02, parent=root)
    rbox(name + '_cushion', (0, 0.02, T / 2 - 0.01), (W, D, T - 0.02), 'seats_black', 'seats', bev=0.06, segs=6, parent=root)
    # cushion: pleats run across the bench; piping between them and along the front edge
    py = [-0.16 + 0.072 * j for j in range(6)]
    for j in range(5):
        rbox(f'{name}_pleat{j}', (0, 0.02 + (py[j] + py[j + 1]) / 2, T - 0.022), (W - 0.16, 0.062, 0.036),
             'seats_black', 'seats', bev=0.017, segs=4, parent=root)
    for j, yy in enumerate(py):
        rbox(f'{name}_pipe{j}', (0, 0.02 + yy, T - 0.016), (W - 0.20, 0.015, 0.018),
             'seats_white', 'seats', bev=0.0072, segs=3, parent=root)
    rbox(name + '_pipe_front', (0, 0.02 + D / 2 - 0.035, T - 0.006), (W - 0.10, 0.016, 0.016),
         'seats_white', 'seats', bev=0.0075, segs=3, parent=root)
    piv = bpy.data.objects.new(name + '_back_pivot', None)
    link(piv, 'seats')
    piv.parent = root
    piv.location = (0, -D / 2 + 0.03, T)
    piv.rotation_euler = (tilt, 0, 0)
    for xc in (-0.275, 0.275):
        rbox(f'{name}_back{xc:+.2f}', (xc, -0.05, back_h / 2 + 0.01), (0.53, 0.14, back_h), 'seats_black', 'seats',
             bev=0.10, segs=6, parent=piv)
        ph = back_h - 0.17
        px = [-0.165 + 0.0825 * j for j in range(5)]
        for j in range(4):
            rbox(f'{name}_back_pleat{xc:+.2f}{j}', (xc + (px[j] + px[j + 1]) / 2, 0.016, back_h / 2 + 0.02),
                 (0.074, 0.03, ph), 'seats_black', 'seats', bev=0.016, segs=4, parent=piv)
        for j, dx in enumerate(px[1:-1]):
            rbox(f'{name}_back_pipe{xc:+.2f}{j}', (xc + dx, 0.022, back_h / 2 + 0.02), (0.015, 0.02, ph + 0.01),
                 'seats_white', 'seats', bev=0.007, segs=3, parent=piv)
    return root


bench('bench_front', SEAT_F, +1, BOX_TOP, back_h=0.55)
bench('bench_middle', SEAT_M, +1, BOX_TOP, back_h=0.55)
bench('bench_rear', SEAT_R, -1, 0.86, back_h=0.42, tilt=0.05)

# --------------------------------------------------------------------------
# LIGHTS: wraparound lenses shrink-wrapped onto the nose, sweeping back along the cowl
# --------------------------------------------------------------------------
def surface_patch(name, target, u_dirs, z_lo, z_hi, mat, offset, thick, nv=6, centre=(0.0, 1.25)):
    """Lens patch lying on the target surface. For each u a horizontal ray direction
    (pointing outward from `centre`) is cast inward onto the evaluated target."""
    from mathutils.bvhtree import BVHTree
    dg = bpy.context.evaluated_depsgraph_get()
    tree = BVHTree.FromObject(target, dg)
    verts, faces = [], []
    nu = len(u_dirs) - 1
    for iu, ang in enumerate(u_dirs):
        u = iu / nu
        d = Vector((math.sin(ang), math.cos(ang), 0.0))
        for iv in range(nv + 1):
            z = z_lo(u) + (z_hi(u) - z_lo(u)) * iv / nv
            o = Vector((centre[0], centre[1], z)) + d * 2.0
            hit, nrm, _, _ = tree.ray_cast(o, -d, 4.0)
            if hit is None:
                hit, nrm = o - d * 1.5, d
            n = nrm.normalized()
            if n.dot(d) < 0:
                n = -n
            verts.append(tuple(hit + n * offset))
    for iu in range(nu):
        for iv in range(nv):
            a = iu * (nv + 1) + iv
            faces.append((a, a + nv + 1, a + nv + 2, a + 1))
    ob = mesh_obj(name, verts, faces, mat, 'lights')
    so = ob.modifiers.new('solid', 'SOLIDIFY')
    so.thickness = thick
    so.offset = 0.0
    return ob


def smooth(a, b):
    return lambda u: a + (b - a) * (3 * u * u - 2 * u * u * u)


# ray angles from straight ahead (0) round the nose corner towards the side (~80 deg)
HL_ANG = [math.radians(28 + 3.4 * i) for i in range(15)]
for s in (-1, 1):
    tag = 'LR'[s > 0]
    angs = [s * a for a in HL_ANG]
    surface_patch(f'headlight_{tag}', front, angs, smooth(0.775, 0.875), smooth(0.895, 0.93), 'headlights', 0.006, 0.012)
    surface_patch(f'headlight_drl_{tag}', front, angs[1:-1], smooth(0.782, 0.880), smooth(0.797, 0.890), 'headlight_led', 0.013, 0.004, nv=1)
    # projector bowl inside the lens
    bpy.ops.mesh.primitive_uv_sphere_add(radius=0.032, location=(s * 0.34, 1.648, 0.845), segments=24, ring_count=12)
    pj = bpy.context.active_object
    pj.name = f'headlight_projector_{tag}'
    for c in pj.users_collection:
        c.objects.unlink(pj)
    link(pj, 'lights')
    pj.data.materials.append(MATS['headlight_led'])
    pj.data.shade_smooth()
    rbox(f'taillight_{tag}', (s * 0.46, -1.688, 0.745), (0.13, 0.03, 0.06), 'taillights', 'lights', bev=0.012)

# wide black mesh grille between the headlights (trapezoid, wider at the top)
gv = [(-0.20, 1.70, 0.655), (0.20, 1.70, 0.655), (0.235, 1.68, 0.905), (-0.235, 1.68, 0.905)]
g = mesh_obj('grille', gv, [(0, 1, 2, 3)], 'trim', 'trim', smooth=False)
so = g.modifiers.new('solid', 'SOLIDIFY'); so.thickness = 0.10; so.offset = 1.0
bevel(g, 0.02, 3)
for i in range(8):
    z = 0.672 + i * 0.03
    w = 0.19 + (z - 0.655) / 0.25 * 0.035
    y = 1.703 - (z - 0.655) / 0.25 * 0.02
    rbox(f'grille_bar_h{i}', (0, y, z), (2 * w, 0.010, 0.008), 'frame', 'trim', bev=0.003, segs=2)
for i in range(-6, 7):
    rbox(f'grille_bar_v{i:+d}', (i * 0.03, 1.694, 0.78), (0.008, 0.010, 0.235), 'frame', 'trim', bev=0.003, segs=2,
         rot=(-0.08, 0, 0))

# --------------------------------------------------------------------------
# WHEELS
# --------------------------------------------------------------------------
for s in (-1, 1):
    wheel(f'wheel_front_{"LR"[s > 0]}', s * TX, FA)
    wheel(f'wheel_rear_{"LR"[s > 0]}', s * TX, RA)

# --------------------------------------------------------------------------
# PACK: generic rounded slab under the middle bench (hidden by default)
# --------------------------------------------------------------------------
pk = rbox('pack', (0, SEAT_M, 0.62), (0.88, 0.42, 0.28), 'pack', 'pack', bev=0.04)
pk.hide_render = True

# cutters stay out of renders
coll('cutters').hide_render = True
coll('cutters').hide_viewport = True

# --------------------------------------------------------------------------
# Curves -> meshes (clean bounds, one object type for masks / export)
# --------------------------------------------------------------------------
dg = bpy.context.evaluated_depsgraph_get()
for ob in [o for o in scene.objects if o.type == 'CURVE']:
    me = bpy.data.meshes.new_from_object(ob.evaluated_get(dg))
    me.shade_smooth()
    new = bpy.data.objects.new(ob.name, me)
    for c in ob.users_collection:
        c.objects.link(new)
    new.matrix_world = ob.matrix_world.copy()
    cu = ob.data
    bpy.data.objects.remove(ob)
    bpy.data.curves.remove(cu)
    new.name = new.name.split('.')[0]

# --------------------------------------------------------------------------
# Save
# --------------------------------------------------------------------------
out = os.path.join(HERE, 'cart.blend')
bpy.ops.wm.save_as_mainfile(filepath=out, compress=True)
print('saved', out)
