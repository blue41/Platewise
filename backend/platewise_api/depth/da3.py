"""Depth Anything 3, metric model, running locally with PyTorch (Apple GPU when available).

Weights: Hugging Face depth-anything/DA3METRIC-LARGE (Apache-2.0), pinned to a
revision and read from HF_HOME (backend/.models by default) without network
access at request time. Run `python -m platewise_api.depth.setup` once to
download them.
"""

from __future__ import annotations

import logging
import os
import threading

import numpy as np

from .base import DepthEstimate, DepthUnavailable, focal_pixels

log = logging.getLogger("platewise_api")

REPO = "depth-anything/DA3METRIC-LARGE"
REVISION = "4010e39f3634a45bc60553321fb49fb760bd594e"
PROCESS_RES = 504  # the model's default long edge
PATCH = 14
#: The metric model predicts "canonical" depth: metres = output * focal_px / 300.
CANONICAL_FOCAL = 300.0


class Da3MetricProvider:
    name = "da3metric-large"

    def __init__(self, device: str | None = None, process_res: int = PROCESS_RES):
        self.device_name = device
        self.process_res = process_res
        self._net = None
        self._torch = None
        self._lock = threading.Lock()

    def load(self) -> None:
        try:
            import torch
        except ImportError as e:  # the depth runtime isn't installed in this venv
            raise DepthUnavailable("torch is not installed") from e
        # Some torch builds no longer ship torch.jit.script, which the model code uses as a decorator.
        if not hasattr(torch.jit, "script"):
            torch.jit.script = lambda f: f  # type: ignore[attr-defined]
        try:
            from depth_anything_3.cfg import create_object, load_config
            from depth_anything_3.registry import MODEL_REGISTRY
            from huggingface_hub import hf_hub_download
            from safetensors.torch import load_file
        except ImportError as e:
            raise DepthUnavailable("depth model package is not installed") from e
        os.environ.setdefault("HF_HUB_OFFLINE", "1")
        try:
            weights = hf_hub_download(REPO, "model.safetensors", revision=REVISION)
        except Exception as e:
            raise DepthUnavailable("depth model weights are not downloaded") from e
        net = create_object(load_config(MODEL_REGISTRY["da3metric-large"]))
        state = {k.removeprefix("model."): v for k, v in load_file(weights).items()}
        missing, unexpected = net.load_state_dict(state, strict=False)
        if missing or unexpected:
            raise DepthUnavailable(f"weights don't match the model ({len(missing)} missing, {len(unexpected)} unexpected)")
        device = self.device_name or ("mps" if torch.backends.mps.is_available() else "cpu")
        self._net = net.to(device).eval()
        self._torch = torch
        self._device = torch.device(device)
        self._mean = torch.tensor([0.485, 0.456, 0.406], device=self._device).view(3, 1, 1)
        self._std = torch.tensor([0.229, 0.224, 0.225], device=self._device).view(3, 1, 1)
        # The first pass compiles kernels (a couple of seconds); do it now, not on a user's photo.
        self.estimate(np.full((378, 504, 3), 128, np.uint8), 26.0)
        log.info("depth model ready on %s", device)

    def estimate(self, rgb: np.ndarray, focal_35mm: float) -> DepthEstimate:
        if self._net is None:
            raise DepthUnavailable("depth model is not loaded")
        torch = self._torch
        from PIL import Image

        h0, w0 = rgb.shape[:2]
        s = self.process_res / max(h0, w0)
        w = max(PATCH, round(w0 * s / PATCH) * PATCH)
        h = max(PATCH, round(h0 * s / PATCH) * PATCH)
        resized = np.asarray(Image.fromarray(rgb).resize((w, h), Image.BICUBIC), dtype=np.uint8)
        with self._lock, torch.no_grad():
            x = torch.from_numpy(resized.copy()).to(self._device).permute(2, 0, 1).float() / 255.0
            x = ((x - self._mean) / self._std)[None, None]
            dtype = torch.float16 if self._device.type in ("mps", "cuda") else torch.bfloat16
            with torch.autocast(self._device.type, dtype=dtype):
                out = self._net(x)
            raw = out["depth"].float()[0, 0].cpu().numpy()
        f = focal_pixels(focal_35mm, w, h)
        depth = raw * (f / CANONICAL_FOCAL)
        return DepthEstimate(depth_m=depth.astype(np.float32), fx=f, fy=f, cx=w / 2, cy=h / 2)
