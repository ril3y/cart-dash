# ComfyUI realism pass

Photoreal studio versions of the Blender renders (`../blender/out/`). The geometry
stays pixel-aligned, so the Blender masks (`../blender/out/masks/<view>/`) apply to
these images unchanged.

| file | source render | masks |
|---|---|---|
| `front_lights_off.png` | `front_lights_off.png` | `masks/front/` |
| `front_lights_on.png` | `front_lights_on.png` | `masks/front/` |
| `side.png` | `side.png` | `masks/side/` |
| `side_xray.png` | `side_xray.png` | `masks/side_xray/` |

Each output is RGBA at the render's native size. The alpha is the Blender beauty
alpha (there is no background-removal model on the server), so the windshield stays
see-through just as in the Blender PNG. `workflows/<view>.json` holds the exact
API-format workflow that produced each image. `depth/` holds the depth guides.

## How it works
`comfy_pass.py run <view> [options]` does the following:
1. It composites the beauty over its contact shadow on plain studio grey (236, 237, 239)
   and scales it by 0.8 to an SDXL-friendly size (front 1024x1280, side 1280x800).
2. It uploads that image and the depth guide, then queues the workflow. The workflow
   uses RealVisXL V5 with img2img from the render. Two controlnet-union-sdxl promax
   passes are chained: the depth pass (`SetUnionControlNetType` depth) uses Blender's
   Z pass, rendered with `render_views.py -- front side side_xray --depth --out DIR`
   with the glass ignored. The canny pass uses ComfyUI's `Canny` node on the render
   (0.15/0.35).
3. It scales the result back to native size with Lanczos, applies the Blender alpha,
   and saves `<view>.png`, `<view>_flat.png` (on grey) and `<view>_workflow.json`.
4. It runs `check`. The prompt carries "no text/logo" negatives, and the owner's photos
   are never used as input or guide.

Sampler settings: dpmpp_2m karras, 30 steps, cfg 5, ControlNet end 0.85.

| view | denoise | depth | canny | seed |
|---|---|---|---|---|
| front_lights_off | 0.50 | 0.65 | 0.55 | 1001 |
| front_lights_on | 0.50 | 0.65 | 0.55 | 1001 |
| side | 0.42 | 0.65 | 0.55 | 7 |
| side_xray | 0.50 | 0.65 | 0.55 | 1001 (x-ray prompt) |

Re-running the front command reproduces the committed image exactly (mean abs diff 0).
Each run takes about 25 to 30 s on the RTX 3060 Ti.

## What was tried
- Front at denoise 0.40: almost identical to the render, so there was little realism gain.
- Front at **0.50** (chosen): photographic paint and plastic, softer studio light, and faint lens
  detail inside the headlight bands. The outlines are unchanged.
- Front at 0.58 with ControlNet 0.75/0.65: it invented projector lenses. The edge hit fell
  to 0.91.
- Front at 0.50, cfg 6, seed 2024: the grille texture drifted.
- Side at 0.50: it shaded the seat boxes into odd panels. **0.42** (chosen) is cleaner and
  keeps the split-spoke rims.

## Alignment (`comfy_pass.py check <view> <png>`)
Two measures, both against `masks/<view>/body_paint.png`:
- The edge hit rate is the share of mask-boundary pixels that have a strong image edge
  within 1 px.
- The best shift is the integer offset (±8 px) that best correlates the result's gradients
  with the render's.

| view | edge hit: Blender render | edge hit: ComfyUI | best shift |
|---|---|---|---|
| front_lights_off | 0.978 | 0.962 | (0, 0) |
| front_lights_on | 0.983 | 0.920 | (0, 0) |
| side | 0.914 | 0.932 | (0, 0) |
| side_xray | 0.751 | 0.647 | (0, 0) |

No view drifts, and the boundaries hold to within about a pixel, as the red-outline
overlay (`comfy_pass.py overlay`) confirms. The lower front_lights_on figure comes from
the softened LED-strip glow edge. The side_xray figure is low for both images because
the ghosted panels have weak edges.

## Known limits
- The masks tint the body correctly, but a few fine details come from the model, not the
  geometry. Examples are the reflections and the lens internals in the headlight bands,
  so a recolour tints those slightly differently.
- No 3/4 or top views yet. The same script handles them once a depth guide is rendered
  for them and an entry is added to `VIEWS`.
