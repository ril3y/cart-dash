# ComfyUI availability and a Tesla-style asset pipeline (research, 2026-10-17)

## TL;DR
- **ComfyUI is not installed or running anywhere we checked.** The Mac has no ComfyUI directories, no Python env for it, and nothing listening on :8188. BEAST has only an **unextracted portable archive** (`X:\Desktop\ComfyUI\ComfyUI_windows_portable_nvidia.7z`, 1.18 GB, dated 2025-02-13), an **empty** `X:\Development\ComfyUI`, and **no model files** (.safetensors/.ckpt/.gguf). Nothing on 192.168.1.0/24 answers on :8188.
- **BEAST's RTX 3080 is not currently usable.** `nvidia-smi` fails ("couldn't communicate with the NVIDIA driver"). PnP lists `NVIDIA GeForce RTX 3080` as **CM_PROB_PHANTOM**, which means Windows remembers it but it is not enumerated now. Its last arrival was 2026-08-12. The only live GPU is the Ryzen iGPU ("AMD Radeon(TM) Graphics"). The board is a B650I AORUS ULTRA (mini-ITX), with a Ryzen 9 9900X3D and 94 GB RAM. Before BEAST can do any GPU work, the owner has to reseat the card, reconnect its power, or reinstall the driver.
- **The Mac mini (Apple M4, 10-core GPU, 16 GB unified memory, macOS 26.7.1)** can run ComfyUI on MPS. SDXL-class models are realistic there, at an estimated tens of seconds to about a minute per 1024² image. Flux-class and Qwen-Image-class (12–20B) models are marginal: they need GGUF quantization and run slowly.
- **Recommendation:** run ComfyUI headless on BEAST once the 3080 is back (10 GB VRAM plus 94 GB system RAM for offload), and drive it from a Mac-side script over the HTTP/WebSocket API. Get geometric consistency from a **3D proxy** (a simple Blender blockout, or an image-to-3D mesh) rendered from fixed cameras into depth/line passes, then let ControlNet "paint" it. Do state variants (charging glow, lights) as **separate overlay layers** composited in Flutter, not as whole re-generations. Prefer Apache-2.0/MIT-licensed models. Use no logos.

## 1. Findings: what exists today

### Mac mini (local)
| Check | Result |
|---|---|
| `~/ComfyUI*`, `~/*/ComfyUI*`, `~/Documents/ComfyUI*`, `~/Library/Application Support/ComfyUI*`, `/Applications/ComfyUI*` | none |
| `find ~ -maxdepth 4 -iname '*comfy*'`, `find /Volumes/External/projects -maxdepth 3 -iname '*comfy*'` | none |
| `lsof -iTCP:8188 -sTCP:LISTEN`, `ps aux \| grep -i comfy` | none |
| Python | `/opt/homebrew/bin/python3`, `uv` present; no conda; no ComfyUI venv |
| Hardware | Apple M4, 10 GPU cores, 16 GB (`hw.memsize`=17179869184), 548 GB free; display 5120×1440 @ DPR 1 |
| Other image tools | No Blender, Draw Things, or DiffusionBee in /Applications |

### BEAST (192.168.1.57, read-only PowerShell over ssh)
| Check | Result |
|---|---|
| `nvidia-smi` (exists at `C:\Windows\System32\nvidia-smi.exe`) | **fails**: NVIDIA driver not reachable |
| `Win32_VideoController` | Microsoft Remote Display Adapter, AMD Radeon(TM) Graphics (iGPU, 2 GB shared) |
| `Get-PnpDevice -Class Display` | `NVIDIA GeForce RTX 3080 \| Unknown \| CM_PROB_PHANTOM`; `DEVPKEY_Device_LastArrivalDate` 2026-08-12 |
| CPU/RAM/board | AMD Ryzen 9 9900X3D, 94 GB, B650I AORUS ULTRA |
| ComfyUI dirs | `X:\Desktop\ComfyUI\` holds only `ComfyUI_windows_portable_nvidia.7z` (1.18 GB, 2025-02-13); `X:\Development\ComfyUI\` has 0 items |
| Model files (`*.safetensors, *.ckpt, *.gguf`, depth 5 on X:, E:, D:) | none |
| HF cache `C:\Users\riley\.cache\huggingface\hub` | trocr-base/large-handwritten, clip-vit-large-patch14, all-mpnet-base-v2 (none are image generators) |
| Port 8188 / ComfyUI process | none (several python.exe for MCP servers and other projects) |
| Other | Ollama installed (no models listed); `X:\Projects\DepthMap\models` exists but is empty or small |
| Disk free | C: 99 GB, D: 30 GB, E: 119 GB, **X: 2156 GB** (put models here) |

### LAN
- A TCP probe of 192.168.1.1–254 on :8188 found no open hosts.

### Head unit display (affects output sizes)
- eBay 364588508619 returns 403 to automated fetch and is not indexed, so the **resolution is unconfirmed**. The sibling note `research-devenv.md` reached the same result and proposes designing against **1024×600 @ DPR 1.0** and **1280×720 @ DPR 1.0/1.5**, with 2000×1200 as the "2K" option. Confirm with `adb shell wm size; adb shell wm density`.

## 2. Hardware fit (once a GPU is available)
| Box | SDXL (+ControlNet) | FLUX.1 schnell/dev (12B) | FLUX.2 klein 4B | Qwen-Image-Edit-2511 (20B) |
|---|---|---|---|---|
| BEAST w/ RTX 3080 10 GB + 94 GB RAM | comfortable, a few s/img | fp8 or GGUF Q8 with offload, workable | fits (~8–13 GB quoted) | GGUF Q4–Q5 + offload, slow but workable |
| Mac mini M4 16 GB (MPS) | workable, est. tens of s/img; use `--force-fp16` | GGUF Q4 only, slow | borderline | not practical |
| No GPU (BEAST iGPU/CPU) | minutes per image; not practical | no | no | no |

The figures are from secondary guides (see Sources). Benchmark on the target box before committing.

## 3. Proposed asset pipeline

### 3.1 Art direction ("Tesla-app vibe" without copying Tesla)
- Near-black charcoal backdrop (#0E0F11–#16181B), one large soft key light from top-front, a subtle rim light, a soft contact shadow, and a faint reflective floor. Desaturated body paint in the cart's real color, chrome/rubber kept realistic, no text.
- Hero composition: three-quarter front view at a low camera (about 15° elevation, 35° azimuth), cart about 65% of frame width, generous headroom for overlaid stats.
- Keep lighting identical across every view by fixing the light rig in the 3D proxy (see 3.2) or by using the same prompt block, seed family and background plate.
- Typography and iconography come from the app (vector), not from generated images.

### 3.2 Getting consistent views of one cart (the hard part)
Diffusion alone drifts between views: roof shape, seat count, wheel style and proportions change. Three tiers, from cheapest to most consistent:

1. **Photo → ControlNet (quick start).** Take your own photos of the cart (side, front 3/4, rear 3/4) on a plain background. Use them, not Bintelli marketing images (copyright). Extract depth (Depth Anything V2) and lineart/canny, then run SDXL + ControlNet (depth ~0.6–0.8 + canny ~0.3–0.5) with a "studio product render, dark background" prompt and img2img denoise ~0.45–0.6 from the photo. Good 3/4 and side views. **No top view**, because you can't photograph that easily.
2. **Single image → multi-angle edit.** Qwen-Image-Edit-2511 with the "Multiple-Angles" LoRA (ComfyUI nodes `ComfyUI-qwenmultiangle` / "Qwen Image Edit 2511 Angle Camera" expose azimuth/elevation/zoom) can re-pose one clean hero into other angles while keeping identity. Workflow authors say it works best for a single subject on a clean background, which fits this case. 20B parameters, so it needs BEAST.
3. **3D proxy → render passes → diffusion (recommended for the whole set).**
   - Get a mesh: (a) a 1–2 hour Blender blockout from the owner's tape measurements (wheelbase, roof height, seat rows), or (b) image-to-3D from a clean photo (TRELLIS is MIT; Hunyuan3D-2 uses the Tencent Hunyuan Community License with territory limits). Both have ComfyUI node packs, but a mesh you can open in Blender is the point.
   - Fixed cameras: `top_ortho`, `side_ortho`, `front34`, `rear34`, plus close-ups (charge port, battery bay, headlights, tires). One fixed light rig.
   - Per camera, render depth, normal, line/freestyle and an object-ID mask. Feed depth+line to ControlNet (SDXL Union/ProMax, or Flux/Qwen ControlNet equivalents). Use the **same seed and prompt block** for every view. The mask gives an exact alpha, so background removal is not needed.
   - Optional "skip diffusion" path: a decent Blender Eevee/Cycles material pass may already look premium enough. Then use ComfyUI only for backgrounds and stylization.
   - This is the only tier that gives a true **top-down view** (Tesla-style tire/door diagram) whose geometry matches the 3/4 hero, so tap targets such as "headlights" or "charge port" line up with fixed pixel coordinates.

### 3.3 State variants: layer them, don't regenerate
| State | How |
|---|---|
| Charging | Base hero + an additive glow PNG (green/teal halo at the charge inlet and a cable glow) + an animated shimmer in Flutter. Generate the glow by inpainting on the masked port area, or paint it in comp. |
| Headlights / tail lights on | Inpaint lights only (mask from the 3D ID pass) into a separate layer, exported as an alpha overlay; cross-fade in-app. |
| Night / day | Two background plates; the cart layer stays the same. |
| Faults / warnings | Tinted region highlights (motor, battery, controller) from the 3D ID masks, drawn by Flutter (shader or ColorFiltered), not baked in. |
| Doors/covers/seat-back flip (if any) | A separate mesh pose in the 3D proxy, rendered through the same camera. |

Layering keeps the APK small, allows animation, and keeps every state pixel-aligned.

### 3.4 Other asset classes
- **Backgrounds/wallpapers** (home, charging screen, mini-app "store" banners): SDXL/FLUX text-to-image, abstract dark gradients, golf course at dusk, garage. Generate at 2048×1152 or larger and crop per panel.
- **Mini-app tiles / app-store art**: one shared "tile style" prompt + IP-Adapter style reference (or a small style LoRA trained on 10–20 approved tiles), 512×512, rounded-rect safe area. Each mini-app manifest can name its tile, so the pipeline batch-renders tiles for new mini-apps.
- **UI icons** (battery, bolt, fan, temp, speed, BLE, fault): **don't diffuse these.** Use a vector set (Material Symbols, Apache-2.0; Lucide, ISC; Phosphor, MIT) for crispness and consistency at 24–48 dp. Generate only the large decorative illustrations.
- **Splash / boot logo**: an original wordmark. No Tesla "T", no Bintelli mark.

### 3.5 Post-processing chain (in ComfyUI or a Python step)
1. Background removal, if not using 3D masks: **BiRefNet** (MIT) via a ComfyUI node or `rembg`. Avoid RMBG-2.0 (CC BY-NC 4.0) if the app may ever be distributed.
2. Upscale: Real-ESRGAN x4plus (BSD-3) or a model-based 2x. Check the license of community upscalers (e.g. 4x-UltraSharp is CC BY-NC-SA) before shipping.
3. Edge cleanup: alpha matting / defringe against a dark background (prevents white halos on the charcoal UI).
4. Export per density as **WebP with alpha** (Flutter decodes it on Android), plus PNG masters in a non-shipped folder.
5. Write a provenance JSON per asset: workflow hash, model files + SHA256, seed, prompts, ControlNet strengths, source photo.

### 3.6 Output sizes
The panel is unknown, so design for a 1280×720 logical canvas and verify on 1024×600. Flutter's `AssetImage` resolves `1.5x/`, `2.0x/` and `3.0x/` variants automatically.

| Asset | On-screen (logical px @1280×720) | Ship as 1x / 1.5x / 2x |
|---|---|---|
| Hero cart 3/4 (transparent) | ~800×450 | 800×450 / 1200×675 / 1600×900 |
| Top-down cart (transparent) | ~300×600 (portrait in a side panel) | 300×600 / 450×900 / 600×1200 |
| Side profile (transparent) | ~640×300 | 640×300 / 960×450 / 1280×600 |
| Full-screen background | 1280×720 | ship one 2000×1200 (covers 2K panels; cropped for 1024×600 at 1.707 and 1280×720 at 1.778) |
| Mini-app tile | 160×160 | 160 / 240 / 320 (generate at 512 or 1024) |
| Charging/lights overlays | same canvas as hero | same as hero, alpha |

Generate masters at the model's native size (SDXL ~1024² or 1344×768; Flux/Qwen ~1–1.5 MP), upscale 2x, then downsample. Keep masters at ≥2× the largest shipped size.

### 3.7 Driving ComfyUI headlessly
- Run on BEAST as `python main.py --listen 0.0.0.0 --port 8188` (or the portable `run_nvidia_gpu.bat` with `--listen`), firewalled to the LAN. On the Mac it would be `--force-fp16`.
- Build each workflow once in the UI, then **export in API format** ("Save (API)") into the repo as `workflows/<name>.api.json`.
- A Mac-side script (Python + `websocket-client`, or Dart) does:
  1. `POST /upload/image` for reference photos and render passes.
  2. Loads the API JSON and patches node inputs by node id/title: prompt, seed, ControlNet image, camera name, size.
  3. `POST /prompt` with `{"prompt": <graph>, "client_id": <uuid>}` and gets back `prompt_id`.
  4. Listens on `ws://beast:8188/ws?clientId=<uuid>` for progress. It is done when an `executing` message arrives with `node == null` for that `prompt_id`.
  5. `GET /history/<prompt_id>` lists the outputs, then `GET /view?filename=…&subfolder=…&type=output` downloads them (or uses `SaveImageWebsocket` to stream bytes).
  6. Post-processes, writes `assets/…/{1.0x,1.5x,2.0x}/name.webp` + `provenance/name.json`.
  - Useful extras: `GET /object_info` (validate node names/inputs before submit), `GET /queue`, `POST /interrupt`.
- Make it **manifest-driven**: `art/assets.yaml` lists each asset id, workflow, camera, prompt fragments, seeds, sizes and states. `make art` regenerates only entries whose manifest hash changed. Seeds are pinned for reproducibility.
- Human curation step: generate N=4–8 candidates per asset into `art/candidates/`, pick one, and record the chosen seed in the manifest.
- Official reference scripts are in the ComfyUI repo `script_examples/` (`basic_api_example.py`, `websockets_api_example.py`, `websockets_api_example_ws_images.py`).

### 3.8 Recommended model set (license-aware)
| Role | First choice | Alternative | License note |
|---|---|---|---|
| Base T2I / ControlNet painting | SDXL base 1.0 (+ a permissive finetune) | FLUX.2 klein 4B | SDXL: CreativeML OpenRAIL++-M (commercial OK with use restrictions). klein 4B: Apache-2.0. klein 9B / FLUX.1-dev: non-commercial weights license. Community SDXL finetunes vary, so check each. |
| Fast drafts | FLUX.1 schnell | SDXL Lightning/Hyper LoRA | schnell: Apache-2.0 |
| Multi-view / edits / inpaint states | Qwen-Image-Edit-2511 + Multiple-Angles LoRA | Flux Fill / Kontext | Qwen-Image-Edit: Apache-2.0 (verify the LoRA repo's license file) |
| ControlNet | SDXL ControlNet Union (ProMax) depth+canny | Qwen/Flux ControlNet | check per repo |
| Preprocessors | Depth Anything V2 (Small is Apache-2.0; larger variants CC BY-NC), lineart | MiDaS | prefer Small for shipping |
| Image→3D (optional) | TRELLIS (MIT) | Hunyuan3D-2 (Tencent community license, territory limits) | |
| Background removal | BiRefNet (MIT) | rembg u2net (Apache-2.0) | avoid RMBG-2.0 for distribution |
| Upscale | Real-ESRGAN x4plus (BSD-3) | SUPIR (heavy, license varies) | |

For a private hobby launcher, non-commercial weights are legally fine. Prefer the permissive column so the app or its mini-app store can be published later without redoing the art.

## 4. Licensing and trademark care
- **No Tesla or Bintelli logos, badges, wordmarks or trade dress.** Add `logo, text, watermark, badge, emblem, lettering` to negatives. Run an OCR check (e.g. Tesseract) on every output and reject any with detected text. Inpaint out any accidental badge on the cart's nose or seat backs.
- "Tesla-like" means the *genre* (dark minimal, a hero vehicle render, glanceable tiles). Don't copy Tesla's exact screens, icons, sounds or font (Tesla's UI font is proprietary). Use an open font (Inter, Manrope, Space Grotesk, all SIL OFL).
- Don't use the words "Tesla" or "Bintelli" in the app name or store listing. "for Bintelli Beyond carts" is fine as a factual compatibility statement.
- Reference images: use the **owner's own photos**. Bintelli product photos are copyrighted, so using them as img2img/ControlNet sources makes derivatives.
- Keep the provenance JSON (model + license per asset) so a later public release can be audited.
- AI-generated images may not be copyrightable in the US. That doesn't matter for a private app, but don't count on exclusivity.

## 5. Open questions for the owner
1. **Where is the RTX 3080?** Windows sees it as a phantom device. Was it pulled, is power disconnected, or did the driver break? Nothing GPU-side works on BEAST until it is back.
2. Which ComfyUI host do you want: BEAST (preferred), the Mac mini (SDXL only, slow), or a rented GPU / Comfy Cloud for the heavy Qwen/3D steps? Installing anything is outside this task's rules.
3. Portable 7z (Feb 2025, stale; a fresh portable or ComfyUI Desktop is better) vs a git clone + venv on `X:\`?
4. Can you shoot reference photos of your cart (side, both 3/4s, rear, close-ups of charge port, lights, wheels) and give basic measurements? Color/trim (roof, seat rows, rear seat flip)?
5. Head unit panel: `adb shell wm size` / `wm density` (sets the final export sizes).
6. Is there any intent to distribute (Play store, friends, other Bintelli owners)? That decides between permissive and non-commercial models.
7. Blender in the loop? It isn't installed on either box, but it is the most reliable route to consistent top/side/3-4 views.

## 6. Recommendation (ordered)
1. Restore the 3080 on BEAST and confirm `nvidia-smi` works.
2. Install current ComfyUI on BEAST (`X:\ComfyUI`, models on X:) with ComfyUI-Manager. Initial packs: ControlNet aux preprocessors, BiRefNet, GGUF loader, Qwen multi-angle nodes. Initial models: SDXL base + ControlNet Union, FLUX.2 klein 4B or FLUX.1 schnell, Qwen-Image-Edit-2511 (GGUF Q4/Q5) + Multiple-Angles LoRA, Depth Anything V2 Small, BiRefNet, Real-ESRGAN. (Owner action.)
3. Week-1 spike: tier-1 (photo → ControlNet) hero 3/4 + side on charcoal, to lock the art direction quickly.
4. Then the tier-3 3D proxy for the full consistent set (top/side/3-4/rear + ID masks) and layered state overlays.
5. Add the manifest-driven `art/` folder + API client script, with outputs dropped straight into the Flutter launcher's `assets/` density folders, and mini-app tiles generated from each mini-app's manifest.

## Sources
- Local evidence: commands and outputs above (Mac `find`/`lsof`/`ps`/`sysctl`/`system_profiler`; BEAST PowerShell `nvidia-smi`, `Win32_VideoController`, `Get-PnpDevice`, `Get-ChildItem`). Sibling note: `scratchpad/dash/research-devenv.md` (head-unit resolution unknown, 1024×600 / 1280×720 profiles).
- ComfyUI server API examples: https://docs.comfy.org/development/comfyui-server/api-examples ; repo `script_examples/websockets_api_example.py` (mirror: https://huggingface.co/spaces/Freak-ppa/obj_rem_inpaint_outpaint/blob/52b47398568b3b3cbb467f82ed3f0aa939d3428b/ComfyUI/script_examples/websockets_api_example.py) ; https://9elements.com/blog/hosting-a-comfyui-workflow-via-api/
- FLUX.2 klein license/VRAM: https://help.bfl.ai/articles/7108141705-can-i-run-or-fine-tune-flux-2-klein-locally ; https://www.spheron.network/blog/deploy-flux2-gpu-cloud-production-guide/
- Qwen-Image-Edit-2511 multi-angle: https://comfy.org/p/supported-models/qwen-image-edit-2511-multiple-angles-lora ; https://www.endorlabs.com/ai-model/qwen-qwen-image-edit-2511 ; https://www.sourcepulse.org/projects/22350467 ; https://comfy.icu/node/QwenImageEdit2511AngleCamera
- Mac/MPS performance: https://insiderllm.com/guides/stable-diffusion-mac-mlx/ ; https://localaimaster.com/blog/local-image-generation-mac ; https://mintlify.com/Comfy-Org/ComfyUI/configuration/hardware-support
- Licenses stated from model cards as of my knowledge (SDXL OpenRAIL++-M, FLUX.1 schnell Apache-2.0 / dev non-commercial, BiRefNet MIT, RMBG-2.0 CC BY-NC 4.0, Real-ESRGAN BSD-3, TRELLIS MIT, Depth Anything V2 Small Apache-2.0). **Re-verify each model card before shipping.**
