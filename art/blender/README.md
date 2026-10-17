# Cart 3D model (Blender)

Procedural model of the owner's **2023 Bintelli Beyond 6-passenger lifted** cart
(white body/roof, black frame, black/white seats). It is used for the dashboard's
studio renders: hero front, front 3/4, side, side x-ray and top. Each render comes
with per-part masks so the app can recolour the body at runtime.

```
Blender -b -P build_cart.py                         # -> cart.blend (about 0.5 MB)
Blender -b -P render_views.py -- [views] [--samples 128] [--scale 1.0] [--out DIR] [--quick]
        views: front front34 side side_xray top top_open   (default: all)
        --out writes previews elsewhere; --quick skips masks and shadows (iteration only);
        --depth also writes depth/<view>.png, the ControlNet guide for ../comfy_pass
```
Blender 5.2.2, Cycles on the Metal GPU. Units are metres. The origin is at ground
centre, +Y points forward, +Z up and +X is the cart's right.

## Outputs (`out/`)
| file | what |
|---|---|
| `front_lights_off.png` / `front_lights_on.png` | head-on hero (85 mm, camera just above headlight height), 1280x1600 |
| `front34_lights_off.png` / `front34_lights_on.png` | 3/4 front from the passenger (right) side, 70 mm, 1600x1280 |
| `side.png` | true orthographic left profile, cart facing left, 1600x1000 |
| `side_xray.png` | same camera as `side`. Panels are ghosted, frame drawn solid, generic pack slab (teal) under the middle bench |
| `top.png` / `top_open.png` | orthographic top-down with the front at the top, 900x1600. `top_open` hides the roof (seats/bays visible) at the same scale |
| `<view>_shadow.png` | soft contact shadow only (black + alpha). Composite it under the beauty |
| `masks/<view>/<group>.png` | 8-bit anti-aliased coverage per part group (see below) |
| `render_times.json` | seconds per render on the Apple M4 GPU at 128 samples |

All beauty PNGs are RGBA with a transparent background (`film_transparent`; the
glass is transparent too). The lights_on variants have the emissive LED strips and
projectors switched on. A tight bloom is added in post (numpy) from Cycles' emission pass,
and its core is written into the alpha channel so it stays visible on any background.

### Mask groups
Each material carries a `mask` custom property, and render_views.py writes one
Cycles AOV per group:

| group | materials |
|---|---|
| `body_paint` | white body panels (recolour this one) |
| `roof` | moulded roof |
| `seats` | seats_white + seats_black |
| `wheels` | wheels (alloys) + tyres + wheel_well |
| `frame_trim` | frame (posts, guard, bars) + trim (black plastics) |
| `glass` | windshield |
| `headlights` | headlight lens + LED strip/projector |
| `taillights` | tail lamps |
| `pack` | battery pack slab (side_xray only) |

AOVs record only the first surface a camera ray hits. So the glass mask comes from
the beauty pass, and every other mask comes from a quick second pass with the glass
hidden from camera rays. That means `seats` still covers the seats seen through the
windshield.

To recolour at runtime: `out = beauty * (1 - m) + tint(beauty) * m` with
`m = body_paint`. Because the body is white, multiplying by the colour (or a
luminance-preserving tint) works.

## Dimensions used
| quantity | value | source |
|---|---|---|
| overall length | 3.72 m (12.2 ft). The model measures 3.80 m from guard tube to footrest hanger | dealer listings for Beyond 6 lifted (bintelligolfcarts.com, carsforsale.com) |
| overall height | 2.12 m to roof top (6.9 ft = 2.10 m) | same listings |
| width | 1.24 m roof, 1.17 m body, 1.25 m over the tyres (listings say 3.9 ft = 1.19 m) | same listings. The split between roof/body/track is estimated from photos |
| tyres | 23x10-14 (0.584 m dia, 0.254 m wide) on 14 in rims | listings give "23 in" tyres and 14 in wheels. The section width is a typical value for that size |
| wheelbase | 2.50 m (estimate) | not published for the 6-seat (one listing says "65", no unit). Estimated from `refs/ref_side.png` with perspective correction and from comparable 4+2 lifted carts |
| track | 1.00 m (estimate) | photos |
| floor deck | 0.42 m above ground (lifted) | photos (deck sits just above the hub line) |
| seat cushion top | 0.98 m (rear-facing 1.02 m) | photos, scaled from the floor-to-roof span |
| front-bench back top | about 1.50 m | photos |
| roof underside | 1.95 m, thickness about 0.17 m with a crown | photos |
| ground clearance | about 0.28 m under the frame rails, 0.18 m under the rear diff | photos. One listing says 4.5 in, likely the non-lifted figure |

Sources (reference only, no third-party images are stored in this repo):
- https://bintelligolfcarts.com/ (Beyond 6 lifted listings)
- https://www.carsforsale.com/vehicle/details/126163400 (2026 Beyond, 12.2 x 3.9 x 6.9 ft, 23 in wheels)
- https://www.powersports.com/vehicle/2026-bintelli-beyond+6-6e74a945-279e-4000-ad86-f62f87710b02 (wheelbase "65")
- Owner/dealer photos in `../refs/` (ground truth for shape)

## Accurate vs approximate
**Matches the photos:** the overall proportions and silhouette, the wheel and tyre
size, the lift, the seat layout (2 forward benches + a rear-facing bench over the
rear axle with grab bars and a footrest) and the battery bay under the middle bench.
The colour split also matches: white body/roof, black frame/trim/rockers/flares/guard,
black pleated seats with thin white piping, gloss-black split-spoke dish rims. So do the windshield leaning back about 15°
with its black frame, the roof overhang, the post layout (front, behind the front
bench, between the back-to-back benches), the wide black mesh grille between
wraparound headlights, and the brush guard hugging the bumper.

**Approximate:** the exact wheelbase and track, the hood surface detail (creased centre
panel and pinstripes, but no fine panel gaps), the headlight internals (a
chrome lens plus an LED strip and a projector bowl, not the real optics), the seat
stitching, the wheel spoke profile, the mid-post dogleg shape, the underbody, and
the rear body styling. There are no logos or text anywhere, by design.

The pack is a generic rounded slab, not the real battery layout.
