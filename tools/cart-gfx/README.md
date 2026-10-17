# cart-gfx

A small MCP server that makes Cart Dash art on zeus's ComfyUI
(`http://192.168.1.152:8188`: ComfyUI 0.39, RTX 3060 Ti 8 GB). It runs on the Mac
and talks to ComfyUI over HTTP. zeus's `ycom-gfx` MCP, the X-COM pixel-art tool,
is separate: cart-gfx does not use it or change it.

Claude Code loads it from `cart-dash/.mcp.json` at project scope. Open Claude Code
in `cart-dash/` and approve the `cart-gfx` server.

## Tools

| Tool | What it does |
|---|---|
| `gfx_status` | ComfyUI reachability, GPU and VRAM, queue, installed checkpoints, ControlNets, background-removal and upscale models. |
| `render_view(view, state, seed, variants, layer, …)` | `view` front34 \| side \| rear34 \| top. `state` base \| charging \| lights \| night. `layer` full \| body \| roof \| seats \| wheels \| background. `variants` 1–4 (seeds `seed`…`seed+n-1`). Writes `art/out/<view>/<state>/<recipe-id>.png` and `art/recipes/<recipe-id>.json`. |
| `make_mask(image, part)` | Body-paint, roof, seats or wheels mask for runtime recolouring. Writes `<dir>/masks/<stem>_<part>.png` and an overlay JPEG to check it against. |
| `remove_background(image)` | Writes an RGBA `<stem>_cut.png`. Uses ComfyUI `RemoveBackground` when a model is installed, and otherwise falls back to a local OpenCV GrabCut seeded from the reference outline. |
| `text_check(image)` | A **heuristic** check for text and logos (not OCR). `flagged` means look at the image. A pass means it is probably clean. |
| `list_recipes` / `rerender(recipe)` | Lists recipes. `rerender` re-runs one exactly and compares the result with the original. A re-render on 2026-10-17 came back bit-identical. |

### How a render works (the proven recipe, spec §7.3.3)

1. The tool takes the reference photo for the view (`art/refs/ref_<ref>.png`) and runs
   Canny locally.
2. It drops every edge outside the cart polygon and inside the `exclude` polygons in
   `art/refs/masks.json`. For front34 these are the garage, the grille badge and the
   shelving seen through the windshield. For side they are the dealer sign, the badge
   decals and the carousel UI.
3. It frames the edge map onto the SDXL canvas and uploads it.
4. The graph is RealVisXL V5 + union ControlNet promax in canny mode, strength 0.8,
   end 0.55, 30 steps, dpmpp_2m karras, cfg 5.5 (front34 and side). rear34 has only a
   close rear-seat photo, so it runs weaker (0.5 / 0.4). top has no photo, so it is
   text-to-image only.
5. The output node is `PreviewImage`, so zeus's output folder does not fill up. The
   PNG is downloaded into `art/out`.
6. The prompt comes from the spec's cart facts: 6 seats in 3 rows with the rear bench
   facing back, a white roof on a black frame, black/white striped seats, lifted
   knobby tyres and a brush guard. It never names a brand, and `extra_prompt` refuses
   Bintelli, Tesla, Lester, Garrett and similar names. Logos and text are always in
   the negative prompt.
7. `backdrop="grey"` (the default) renders on a mid-grey sweep, which makes the masks
   and cut-outs much cleaner. `backdrop="charcoal"` is the original full-frame hero
   look.
8. Each recipe records:
   - the checkpoint and ControlNet with their sha256 (from `models.json`, hashed on zeus)
   - seed, prompt, negative prompt and sampler settings
   - ControlNet settings
   - the reference sha256, the edge-map parameters and the edge-map sha256 (with a
     copy in `art/recipes/edges/`)
   - the full ComfyUI graph and the text-check result

Part layers (`layer=body|roof|seats|wheels`) weight that part in the prompt and also
save `<name>_layer.png`, an RGBA cut-out made with the `make_mask` rules.
`layer=background` renders an empty backdrop without ControlNet.

To tune the masks, run `.venv/bin/python -m cart_gfx.preview_masks [out_dir]`. It draws
every polygon over its reference and saves the framed edge map.

## Limits (v1, by design)

- **`make_mask`** applies colour and brightness rules inside region priors. The priors are the reference's part polygons, pushed through the same framing as the edge map:
  - **body:** white and low saturation
  - **roof:** white, inside the roof prior
  - **seats:** everything that is not backdrop
  - **wheels:** dark *and* textured, to pick up the knobby tread

  Masks get loose when a render's pose drifts from the reference: high seed variance, low ControlNet strength, rear34 or top. White seat stripes can leak into body. Black brush-guard parts can leak into wheels. top has no priors and falls back to horizontal bands. Tune with `thresholds` (`white_v`, `white_s`, `dark_v`, `tread_std`, `prior_dilate`, `open_px`, `close_px`, `feather_px`, `bg_threshold`) and always check the overlay.
- **`remove_background` GrabCut fallback:** it is good on the grey backdrop and weaker on dark-on-dark areas, such as black tyres on a charcoal floor. BiRefNet (below) is the proper fix.
- **`text_check`** uses two heuristics. The first finds dense, edge-rich text lines whose middle rows cross many vertical strokes. The second finds rows of five or more glyph-sized blobs with an even baseline and spacing.
  - It flags `cv2.putText` text and the dealer wordmark in `ref_side.png`, and passes clean renders.
  - It misses single-glyph or round emblems (for example a grille badge), heavy script and text under about 8 px.
  - It can false-positive on regular stripes or grilles.
  - `render_view(text_policy="reject")` moves flagged renders to `rejected/`. The default only flags them.
- The spec's `upscale` and `tile_icon` tools are not built yet. No upscale model is installed on zeus.

## Adding BiRefNet to zeus's ComfyUI (owner action, about 1 minute, no restart)

**What I found (read-only, over ssh, 2026-10-17):**
- ComfyUI runs in **Proxmox LXC 107** (hostname `comfyui`). It is unprivileged, with
  idmap 0 → 100000. The rootfs is `/fast-pool/subvol-107-disk-0`, the process is
  `/opt/comfyui-venv/bin/python /opt/comfyui/main.py`, and the user is container root
  (host uid 100000).
- Inside the container, `/opt/comfyui/models` is a symlink to
  `/var/lib/comfyui/models`, which is a mount point.
- On the host, the same model tree is **`/fast-pool/comfyui/ComfyUI/models`**. It holds
  exactly the checkpoints ComfyUI lists. I could not read the mount line in
  `/etc/pve/lxc/107.conf` without root, so this mapping is inferred.
- ComfyUI 0.39 supports BiRefNet natively:
  - `comfy/bg_removal_model.py` and the nodes `LoadBackgroundRemovalModel` and
    `RemoveBackground` load it from the `background_removal` folder.
  - ComfyUI's own "Remove Background (BiRefNet)" blueprint points at
    `https://huggingface.co/Comfy-Org/BiRefNet/resolve/main/background_removal/birefnet.safetensors`.
  - That file is 444,473,596 bytes, sha256
    `9ab37426bf4de0567af6b5d21b16151357149139362e6e8992021b8ce356a154`.
- **Why I did not install it:** `models/background_removal/` is owned by 100000:100000,
  mode 775, and `ril3y` cannot write to it (a `touch` test was denied). Writing there
  needs root or `pct exec`, and I was not allowed to use either.
- **No restart is needed.** ComfyUI's file-list cache is keyed on the folder mtime, so
  the model appears in `LoadBackgroundRemovalModel` on the next request.

Run **one** of these on zeus:

```sh
# A. inside the container (curl is installed there); files end up owned correctly
ssh ril3y@192.168.1.221
sudo pct exec 107 -- sh -c 'cd /var/lib/comfyui/models/background_removal && \
  curl -fL -o birefnet.safetensors.part \
    https://huggingface.co/Comfy-Org/BiRefNet/resolve/main/background_removal/birefnet.safetensors && \
  echo "9ab37426bf4de0567af6b5d21b16151357149139362e6e8992021b8ce356a154  birefnet.safetensors.part" | sha256sum -c - && \
  mv birefnet.safetensors.part birefnet.safetensors'

# B. or from the host, into the bind-mounted folder, then hand it to container root
cd /fast-pool/comfyui/ComfyUI/models/background_removal
sudo curl -fL -o birefnet.safetensors.part \
  https://huggingface.co/Comfy-Org/BiRefNet/resolve/main/background_removal/birefnet.safetensors
echo "9ab37426bf4de0567af6b5d21b16151357149139362e6e8992021b8ce356a154  birefnet.safetensors.part" | sha256sum -c -
sudo chown 100000:100000 birefnet.safetensors.part && sudo chmod 644 birefnet.safetensors.part
sudo mv birefnet.safetensors.part birefnet.safetensors
```

To check it worked, run `gfx_status`. It should show `bg_removal_models: ["birefnet.safetensors"]`
and `remove_background_method: "comfyui"`. After that, `remove_background` (method `auto`
or `comfy`) uses BiRefNet automatically.
BiRefNet loads on the text-encoder device and is about 0.45 GB, so it fits beside SDXL on
the 8 GB card. ComfyUI offloads it between jobs.

## Development

```sh
cd tools/cart-gfx
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
.venv/bin/python -m pytest -q        # unit tests; no network (ComfyUI is faked)
```

`CART_GFX_COMFY_URL` overrides the ComfyUI address, and `CART_GFX_ROOT` overrides the
cart-dash root (the tests use it).
FastMCP comes from `mcp` 1.x. In mcp 2.x it was renamed `MCPServer`, which is why
`requirements.txt` pins `mcp<2`.
