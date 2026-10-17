# Iteration log

Each round followed the same steps: render, composite the render on light grey next
to the owner/dealer photo (`refs/ref_front34.png`, `ref_dealer_front34.png`,
`ref_side.png`, `ref_battery_side.png`), then critique and fix. Rounds 1 to 3 were
checked at half resolution with 32 to 48 samples. The final pass used full
resolution and 128 samples.

## Round 0: first build
- Lofted front shell with boolean wheel arches, box seat pods, rear quarter shell,
  tube frame (curves), revolved tyres with lugs, 6-spoke rims, rounded-box benches,
  roof loft, AOV masks.
- Pipeline fixes: Blender 5 needs `media_type = 'MULTI_LAYER_IMAGE'` and
  `write_still` to get AOV passes into the EXR, and each pass is a separate EXR part
  (read with OIIO `seek_subimage`). Curve bounding boxes were padded by about 1 m,
  which made the perspective framing far too loose, so all curves are converted to
  meshes at the end of the build.

## Round 1: layout and materials
Critique (side vs `ref_side`): the hood was too low and bulbous. The windshield
must lean back (the owner photo makes it look forward-leaning because of
perspective). The roof needs a visor overhang ahead of the windshield. There are
only two pairs of roof posts after the front ones (behind the front bench, and
between the back-to-back benches), not one at the very rear. The front34 camera
was on the wrong side (the photos are taken from the passenger/right side). All the
blacks rendered mid-grey.

Fixes: flat high hood (cowl 1.05 m) with a near-vertical nose. Windshield leans
back 15° from y 0.93 to 0.70. Roof spans y -1.70 to 1.02. Posts were relocated and
given a dogleg. The rear-facing bench moved back over the rear axle so the benches
sit back to back. Lights dropped by about 3x, exposure set to 0, frame metallic
turned off. The front34 azimuth is now +35° (front-right).

## Round 2: coordinator and owner feedback
- Headlights were tiny chrome blobs. They became wraparound lenses that are
  ray-cast onto the evaluated nose surface (`surface_patch`) and sweep back along
  the cowl, with an LED strip and a projector bowl. A first try with a Shrinkwrap
  modifier fragmented. The second try put both lenses behind the grille: the ray
  fan started too close to the centre, so it now covers 28° to 76°.
- The grille was a small vent. It is now a wide trapezoid black mesh (8 horizontal
  and 13 vertical bars) between the lamps, above the black fascia.
- The hood got a raised centre panel (the `ridge` in `rloop`) for the soft crease.
- Seats: black base with three white ribs across each cushion and two white
  vertical stripes per backrest. The cushions are thicker (0.16 m) and the backs
  taller (0.55 m) with black curved armrests.
- Tyres looked like tractor lugs. They are now 23x10-14 all-terrain: a rounded
  carcass, 40 pitches of short (≤10 mm) blocks in 3 staggered rows, and alternating
  shoulder blocks.
- Rims: the owner wanted 5 pairs of thin split spokes reaching the lip, a small cap
  and a dished face. The rims were rebuilt that way.
- Windshield: one panel with a black tube frame, hinge bar removed. The roof is
  thicker (0.17 m) with a crown.
- The brush guard is pulled in to hug the fascia (front tube at y 1.775) and wraps
  back into the flares.
- The rocker is taller (0.33 to 0.51 m) and the footrest bigger (0.34 m deep).

## Round 3: wheels and arches
Critique: the rims still read as flat discs, and the flares hung below the axle
like mudguards.
- Root cause: the rim barrel was a capped cylinder whose end cap sat in front of
  the spokes. It is now an open ring, and the back dish sits 7 cm inboard in a
  pure-black `wheel_well` material, so the spoke gaps read dark. The spokes are
  thicker (20x24 mm) and the hub larger.
- The wheel-arch cut went from 0.405 to 0.375 m and the flares from about 0.44 to
  0.41 m. The flares now stop just above the axle line, hugging the tyre as in
  the photos.
- The roof edge radius went from 0.09 to 0.05 (a less "pill" profile) and the
  exposure from 0 to +0.3 so the white panels read white.

## Round 4: lights, masks and framing
- In lights_on the whole lens turned white, merged into the white nose, and the
  bloom washed it out. The lens is now unlit (chrome). Only the LED strip and the
  projector emit (40 W/m²). The bloom source is limited to saturated pixels inside
  the headlight mask, and the beam cone is longer and fainter.
- The front view had no `seats` mask, because AOVs stop at the glass. A second
  24-sample pass now renders with the glass hidden from camera rays and supplies
  every mask except `glass`.
- `camera_fit_coords` for ortho cameras was unreliable right after a perspective
  view (top_open came out cropped). It was replaced with an explicit fit in camera
  axes.
- Added `top_open` (roof hidden, same scale as `top`) for fault overlays, since the
  plain top view is almost all roof.

## Round 5: seats, rims, hood, glow
Owner-approved fixes, checked on grey composites at full resolution (32-sample
previews via the new `--quick --out` options, then the full set at 128 samples).
- Seats: the fat white bars are gone. Each cushion is now five black pleats across
  the bench with thin white piping cords (15 mm) in the grooves plus a front piping.
  Each backrest half has four vertical black pleats with three thin white pipes. The
  pipes sit below the pleat tops and stop short of the cushion sides, so they don't
  show as white dots in the side profile.
- Rims: rebuilt as a gloss-black dish alloy (clear coat, base 0.018). There are 5 pairs
  of split spokes with flat faces (`spoke()`), joined at a hub recessed 4 cm behind
  the lip and fanning out to a wide stepped lip. There are also 5 lug nuts and a
  centre cap. The windows open onto the pure-black dish, so they read dark in the
  side and 3/4 views.
- Body: the front shell has tighter top radii (0.04 to 0.065 instead of 0.08 to 0.13) and
  two more stations at the nose, so the hood edge and nose hold their shape under
  subsurf. The raised centre panel's edges carry a subsurf crease (0.85) and converge
  from the windshield corners (x ±0.40) towards the grille (±0.22), as the real hood
  lines do. A thin black pinstripe is ray-cast onto each crease (trim, so it stays black
  when the body is recoloured). The front fascia changed from a plain rounded box to a
  loft that wraps round the nose corners into the flares.
- Cream glow blob (front34_lights_on, and a faint halo around front_lights_on). Root
  cause: in the post glow, the beam cones were drawn across the transparent background
  and written into alpha, which left a floating translucent wedge in 3/4. The 40 px
  bloom did the same around the cart. Because the PNG is straight alpha, pixels
  whose alpha rounded to 0 still carried full cream RGB, which shows as a cream
  outline in viewers that ignore alpha. Fixes: the beam cones are removed. The bloom
  source is now the Cycles emission pass, so only the LED strips and projectors glow,
  not chrome or white-paint highlights. The bloom is tight (2/6/16 px), only its core
  extends the alpha, and RGB is zeroed wherever alpha is 0.
- Mask alignment is unchanged: the union of the masks against the beauty alpha has
  IoU 0.89 front, 0.88 front34 and 0.999 side/top (front views are lower because the
  masks include seats behind the transparent glass; side_xray is lower by design).

## Still open / next
- Headlight internals are simplified (a chrome band with an LED strip, not the real
  projector housing). The fascia wraps but has no fog-light pockets.
- The seat backs are rounded rectangles. The real backs are more "D"-shaped with
  stitched bolsters and the seat-belt hardware.
- Rear body: no rear quarter scoop or tail-lamp shapes. There is no roof underside
  detail (dome light, speakers).
- Exact wheelbase/track should be confirmed with a tape measure on the owner's cart.
