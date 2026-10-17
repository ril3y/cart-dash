import json, sys, time, urllib.request, uuid
URL = 'http://192.168.1.152:8188'
seed, out, strength, end = int(sys.argv[1]), sys.argv[2], float(sys.argv[3]), float(sys.argv[4])
pos = ("studio product render of a lifted white electric golf cart, flat white roof canopy on black roll bars, glass windshield with wiper, "
       "black and white striped two-tone seats, rear-facing back seat, black brush guard bumper, black mesh grille, LED headlights, "
       "large black off-road knobby tires, three-quarter front view, isolated on a dark charcoal seamless studio background, "
       "soft rim lighting, subtle floor reflection, photorealistic, automotive photography, high detail")
neg = "logo, badge, emblem, text, watermark, people, garage, shelves, clutter, tools, cartoon, lowres, blurry, deformed"
g = {
 "4": {"class_type": "CheckpointLoaderSimple", "inputs": {"ckpt_name": "RealVisXL_V5.0_fp16.safetensors"}},
 "10": {"class_type": "LoadImage", "inputs": {"image": "ref_front34_canny.png"}},
 "11": {"class_type": "ImageScale", "inputs": {"image": ["10", 0], "upscale_method": "lanczos", "width": 832, "height": 1040, "crop": "center"}},
 "12": {"class_type": "Canny", "inputs": {"image": ["11", 0], "low_threshold": 0.3, "high_threshold": 0.7}},
 "13": {"class_type": "ControlNetLoader", "inputs": {"control_net_name": "controlnet-union-sdxl-1.0-promax.safetensors"}},
 "14": {"class_type": "SetUnionControlNetType", "inputs": {"control_net": ["13", 0], "type": "canny/lineart/anime_lineart/mlsd"}},
 "6": {"class_type": "CLIPTextEncode", "inputs": {"text": pos, "clip": ["4", 1]}},
 "7": {"class_type": "CLIPTextEncode", "inputs": {"text": neg, "clip": ["4", 1]}},
 "15": {"class_type": "ControlNetApplyAdvanced", "inputs": {"positive": ["6", 0], "negative": ["7", 0], "control_net": ["14", 0],
        "image": ["11", 0], "strength": strength, "start_percent": 0.0, "end_percent": end, "vae": ["4", 2]}},
 "5": {"class_type": "EmptyLatentImage", "inputs": {"width": 832, "height": 1040, "batch_size": 1}},
 "3": {"class_type": "KSampler", "inputs": {"seed": seed, "steps": 30, "cfg": 5.5, "sampler_name": "dpmpp_2m", "scheduler": "karras",
       "denoise": 1.0, "model": ["4", 0], "positive": ["15", 0], "negative": ["15", 1], "latent_image": ["5", 0]}},
 "8": {"class_type": "VAEDecode", "inputs": {"samples": ["3", 0], "vae": ["4", 2]}},
 "9": {"class_type": "SaveImage", "inputs": {"filename_prefix": "bintelli_dash_ref", "images": ["8", 0]}},

}
r = urllib.request.urlopen(urllib.request.Request(URL + '/prompt', json.dumps({"prompt": g, "client_id": str(uuid.uuid4())}).encode(), {'Content-Type': 'application/json'}))
pid = json.load(r)['prompt_id']
for _ in range(300):
    time.sleep(2)
    h = json.load(urllib.request.urlopen(f'{URL}/history/{pid}'))
    if pid in h and h[pid].get('status', {}).get('status_str') == 'error':
        print(json.dumps(h[pid]['status'])[:1500]); break
    if pid in h and h[pid].get('outputs'):
        img = h[pid]['outputs']['9']['images'][0]
        q = f"filename={img['filename']}&subfolder={img['subfolder']}&type={img['type']}"
        open(out, 'wb').write(urllib.request.urlopen(f'{URL}/view?{q}').read()); print('saved', out); break
