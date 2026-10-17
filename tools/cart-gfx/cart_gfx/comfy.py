"""Minimal ComfyUI HTTP client (stdlib only) and API-graph builders."""
from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

from .config import UNION_TYPE_CANNY, comfy_url


class ComfyError(RuntimeError):
    pass


class ComfyClient:
    def __init__(self, base_url: str | None = None, timeout: float = 30.0):
        self.base = (base_url or comfy_url()).rstrip("/")
        self.timeout = timeout
        self.client_id = str(uuid.uuid4())

    # -- low level -------------------------------------------------------
    def _get(self, path: str) -> bytes:
        try:
            with urllib.request.urlopen(self.base + path, timeout=self.timeout) as r:
                return r.read()
        except urllib.error.URLError as e:
            raise ComfyError(f"GET {path} failed: {e}") from e

    def get_json(self, path: str):
        return json.loads(self._get(path))

    def post_json(self, path: str, payload: dict):
        req = urllib.request.Request(self.base + path, json.dumps(payload).encode(),
                                     {"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                return json.loads(r.read() or b"{}")
        except urllib.error.HTTPError as e:
            body = e.read().decode("utf-8", "replace")[:2000]
            raise ComfyError(f"POST {path} -> HTTP {e.code}: {body}") from e
        except urllib.error.URLError as e:
            raise ComfyError(f"POST {path} failed: {e}") from e

    # -- API -------------------------------------------------------------
    def system_stats(self) -> dict:
        return self.get_json("/system_stats")

    def queue(self) -> dict:
        return self.get_json("/queue")

    def node_options(self, node: str, input_name: str) -> list[str]:
        """Combo options for a node input; handles both old and new schema shapes."""
        info = self.get_json(f"/object_info/{node}")
        if node not in info:
            return []
        spec = info[node]["input"]["required"].get(input_name)
        if not spec:
            return []
        first = spec[0]
        if isinstance(first, list):
            return list(first)
        if first == "COMBO" and len(spec) > 1 and isinstance(spec[1], dict):
            return list(spec[1].get("options", []))
        return []

    def has_node(self, node: str) -> bool:
        try:
            return node in self.get_json(f"/object_info/{node}")
        except ComfyError:
            return False

    def upload_image(self, data: bytes, filename: str, overwrite: bool = True) -> str:
        boundary = "----cartgfx" + uuid.uuid4().hex
        parts = []
        for name, value in (("overwrite", "true" if overwrite else "false"), ("type", "input")):
            parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n".encode())
        parts.append((f"--{boundary}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"{filename}\"\r\n"
                      "Content-Type: image/png\r\n\r\n").encode() + data + b"\r\n")
        parts.append(f"--{boundary}--\r\n".encode())
        req = urllib.request.Request(self.base + "/upload/image", b"".join(parts),
                                     {"Content-Type": f"multipart/form-data; boundary={boundary}"})
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                res = json.loads(r.read())
        except urllib.error.URLError as e:
            raise ComfyError(f"upload failed: {e}") from e
        name = res["name"]
        return f"{res['subfolder']}/{name}" if res.get("subfolder") else name

    def submit(self, graph: dict) -> str:
        res = self.post_json("/prompt", {"prompt": graph, "client_id": self.client_id})
        if res.get("node_errors"):
            raise ComfyError(f"node errors: {json.dumps(res['node_errors'])[:2000]}")
        return res["prompt_id"]

    def wait(self, prompt_id: str, timeout_s: float = 900.0, poll_s: float = 2.0) -> dict:
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            h = self.get_json(f"/history/{prompt_id}")
            if prompt_id in h:
                entry = h[prompt_id]
                status = entry.get("status", {})
                if status.get("status_str") == "error":
                    raise ComfyError(f"render failed: {json.dumps(status)[:2000]}")
                if status.get("completed") or entry.get("outputs"):
                    return entry
            time.sleep(poll_s)
        raise ComfyError(f"timed out after {timeout_s:.0f}s waiting for {prompt_id}")

    def fetch_output_images(self, entry: dict, node_id: str) -> list[bytes]:
        out = []
        for img in entry.get("outputs", {}).get(node_id, {}).get("images", []):
            q = urllib.parse.urlencode({"filename": img["filename"], "subfolder": img.get("subfolder", ""),
                                        "type": img.get("type", "output")})
            out.append(self._get(f"/view?{q}"))
        return out

    def run(self, graph: dict, save_node: str, timeout_s: float = 900.0) -> tuple[str, list[bytes]]:
        pid = self.submit(graph)
        entry = self.wait(pid, timeout_s)
        imgs = self.fetch_output_images(entry, save_node)
        if not imgs:
            raise ComfyError(f"prompt {pid} finished without images on node {save_node}")
        return pid, imgs


SAVE_NODE = "9"


def build_render_graph(*, checkpoint: str, positive: str, negative: str, width: int, height: int,
                       seed: int, steps: int, cfg: float, sampler: str, scheduler: str,
                       controlnet: str | None = None, control_image: str | None = None,
                       cn_strength: float = 0.8, cn_start: float = 0.0, cn_end: float = 0.55) -> dict:
    """SDXL txt2img graph, optionally conditioned by the union ControlNet in canny mode.

    Mirrors art/refs/proven_recipe_front34.py, minus its unused second Canny
    node: our edge map is computed locally and already sized to the canvas.
    """
    g: dict = {
        "4": {"class_type": "CheckpointLoaderSimple", "inputs": {"ckpt_name": checkpoint}},
        "6": {"class_type": "CLIPTextEncode", "inputs": {"text": positive, "clip": ["4", 1]}},
        "7": {"class_type": "CLIPTextEncode", "inputs": {"text": negative, "clip": ["4", 1]}},
        "5": {"class_type": "EmptyLatentImage", "inputs": {"width": width, "height": height, "batch_size": 1}},
    }
    pos_ref, neg_ref = ["6", 0], ["7", 0]
    if control_image:
        if not controlnet:
            raise ValueError("control_image given without controlnet")
        g["10"] = {"class_type": "LoadImage", "inputs": {"image": control_image}}
        g["13"] = {"class_type": "ControlNetLoader", "inputs": {"control_net_name": controlnet}}
        g["14"] = {"class_type": "SetUnionControlNetType",
                   "inputs": {"control_net": ["13", 0], "type": UNION_TYPE_CANNY}}
        g["15"] = {"class_type": "ControlNetApplyAdvanced",
                   "inputs": {"positive": ["6", 0], "negative": ["7", 0], "control_net": ["14", 0],
                              "image": ["10", 0], "strength": cn_strength, "start_percent": cn_start,
                              "end_percent": cn_end, "vae": ["4", 2]}}
        pos_ref, neg_ref = ["15", 0], ["15", 1]
    g["3"] = {"class_type": "KSampler",
              "inputs": {"seed": seed, "steps": steps, "cfg": cfg, "sampler_name": sampler, "scheduler": scheduler,
                         "denoise": 1.0, "model": ["4", 0], "positive": pos_ref, "negative": neg_ref,
                         "latent_image": ["5", 0]}}
    g["8"] = {"class_type": "VAEDecode", "inputs": {"samples": ["3", 0], "vae": ["4", 2]}}
    # PreviewImage writes to ComfyUI's temp dir only, so renders do not pile up in
    # zeus's output folder; we download and keep the PNG locally.
    g[SAVE_NODE] = {"class_type": "PreviewImage", "inputs": {"images": ["8", 0]}}
    return g


def build_bg_removal_graph(image_name: str, model_name: str) -> dict:
    """LoadImage -> RemoveBackground (foreground MASK, 1 = keep) -> MaskToImage -> PreviewImage."""
    return {
        "1": {"class_type": "LoadImage", "inputs": {"image": image_name}},
        "2": {"class_type": "LoadBackgroundRemovalModel", "inputs": {"bg_removal_name": model_name}},
        "3": {"class_type": "RemoveBackground", "inputs": {"bg_removal_model": ["2", 0], "image": ["1", 0]}},
        "4": {"class_type": "MaskToImage", "inputs": {"mask": ["3", 0]}},
        SAVE_NODE: {"class_type": "PreviewImage", "inputs": {"images": ["4", 0]}},
    }
