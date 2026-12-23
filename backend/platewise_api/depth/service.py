"""Runs depth requests: one at a time, within a deadline, with a short cache.

The browser gives up after 5 s and logs without depth, so the server answers
within DEADLINE_S or says why it couldn't. A request that times out keeps the
model busy until it finishes (a thread can't be interrupted); the next request
waits for the slot only as long as its own deadline allows.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import io
import logging
import threading
import time
from collections import OrderedDict
from dataclasses import dataclass

import numpy as np
from PIL import Image, ImageOps

from .base import DEFAULT_FOCAL_35MM, DepthEstimate, DepthProvider, DepthUnavailable
from .calibrate import Calibration, calibrate

log = logging.getLogger("platewise_api")

DEADLINE_S = 4.5
OUTPUT_LONG_EDGE = 256

#: Error code -> HTTP status. The browser treats every one as "no depth this time".
STATUS = {
    "depth_off": 503,
    "depth_loading": 503,
    "depth_unavailable": 503,
    "depth_busy": 503,
    "depth_timeout": 504,
    "depth_failed": 502,
    "invalid_request": 400,
}


class DepthFailed(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        assert code in STATUS, code
        self.code = code

    @property
    def status(self) -> int:
        return STATUS[self.code]


@dataclass(frozen=True)
class Reference:
    size_m: float
    at: tuple[float, float]


@dataclass(frozen=True)
class _Cached:
    estimate: DepthEstimate
    rgb: np.ndarray  # the photo at the depth grid's size, for calibration


class DepthService:
    def __init__(self, provider: DepthProvider | None, deadline_s: float = DEADLINE_S, cache_size: int = 8, test_delay_s: float = 0.0):
        self.provider = provider
        self.test_delay_s = test_delay_s
        self.deadline_s = deadline_s
        self.state = "off" if provider is None else "loading"
        self._slot = threading.Semaphore(1)
        self._cache: OrderedDict[str, _Cached] = OrderedDict()
        self._cache_size = cache_size
        self._cache_lock = threading.Lock()

    # MARK: Loading

    def start(self, background: bool = True) -> None:
        """Loads the provider (in a thread by default, so the server starts at once)."""
        if self.provider is None:
            return
        if background:
            threading.Thread(target=self._load, name="depth-load", daemon=True).start()
        else:
            self._load()

    def _load(self) -> None:
        started = time.monotonic()
        try:
            self.provider.load()
            self.state = "ready"
            log.info("depth ready in %.1f s (%s)", time.monotonic() - started, self.provider.name)
        except DepthUnavailable as e:
            self.state = "unavailable"
            log.warning("depth unavailable: %s", e)
        except Exception as e:  # never take the server down over depth
            self.state = "unavailable"
            log.error("depth failed to load: %s", type(e).__name__)

    # MARK: Requests

    async def estimate(self, image: bytes, focal_35mm: float | None, reference: Reference | None) -> dict:
        if self.state != "ready":
            raise DepthFailed({"off": "depth_off", "loading": "depth_loading"}.get(self.state, "depth_unavailable"))
        started = time.monotonic()
        focal = focal_35mm or DEFAULT_FOCAL_35MM
        key = hashlib.sha256(image).hexdigest() + f":{focal:.2f}"
        outcome = "ok"
        try:
            cached = self._cached(key)
            if cached is None:
                remaining = self.deadline_s - (time.monotonic() - started)
                try:
                    cached = await asyncio.wait_for(asyncio.to_thread(self._run, image, focal, started), timeout=remaining)
                except TimeoutError:
                    raise DepthFailed("depth_timeout") from None
                self._store(key, cached)
            calibration = Calibration(False, reason="no reference")
            est = cached.estimate
            if reference is not None:
                calibration = calibrate(cached.rgb, est, reference.at, reference.size_m)
                if calibration.applied:
                    est = DepthEstimate(est.depth_m * calibration.scale, est.fx, est.fy, est.cx, est.cy)
            return {
                "frame": _encode(est),
                "calibration": {"applied": calibration.applied, **({"scale": calibration.scale} if calibration.applied else {})},
                "ms": round((time.monotonic() - started) * 1000),
            }
        except DepthFailed as e:
            outcome = e.code
            raise
        finally:
            log.info("depth outcome=%s ms=%d reference=%s", outcome, (time.monotonic() - started) * 1000, reference is not None)

    def _run(self, image: bytes, focal: float, started: float) -> _Cached:
        """Runs in a worker thread: decode, wait for the model, estimate."""
        try:
            with Image.open(io.BytesIO(image)) as img:
                rgb = np.asarray(ImageOps.exif_transpose(img).convert("RGB"))
        except Exception:
            raise DepthFailed("invalid_request") from None
        remaining = self.deadline_s - (time.monotonic() - started)
        if remaining <= 0 or not self._slot.acquire(timeout=remaining):
            raise DepthFailed("depth_busy")
        try:
            if self.test_delay_s:
                time.sleep(self.test_delay_s)
            est = self.provider.estimate(rgb, focal)
        except DepthUnavailable:
            raise DepthFailed("depth_unavailable") from None
        except Exception as e:
            log.error("depth estimate failed: %s", type(e).__name__)
            raise DepthFailed("depth_failed") from None
        finally:
            self._slot.release()
        small = np.asarray(Image.fromarray(rgb).resize((est.width, est.height), Image.BILINEAR))
        return _Cached(est, small)

    def _cached(self, key: str) -> _Cached | None:
        with self._cache_lock:
            hit = self._cache.get(key)
            if hit is not None:
                self._cache.move_to_end(key)
            return hit

    def _store(self, key: str, value: _Cached) -> None:
        with self._cache_lock:
            self._cache[key] = value
            while len(self._cache) > self._cache_size:
                self._cache.popitem(last=False)


def _encode(est: DepthEstimate) -> dict:
    """The depth map, shrunk to OUTPUT_LONG_EDGE, as little-endian uint16 millimetres (0 = no reading)."""
    depth = est.depth_m
    s = min(1.0, OUTPUT_LONG_EDGE / max(est.width, est.height))
    w, h = max(1, round(est.width * s)), max(1, round(est.height * s))
    if (w, h) != (est.width, est.height):
        valid = np.where(np.isfinite(depth) & (depth > 0), depth, 0).astype(np.float32)
        depth = np.asarray(Image.fromarray(valid).resize((w, h), Image.BILINEAR))
    sx, sy = w / est.width, h / est.height
    mm = np.clip(np.nan_to_num(depth, nan=0.0) * 1000.0, 0, 65535).round().astype("<u2")
    return {
        "width": w,
        "height": h,
        "fx": round(est.fx * sx, 3),
        "fy": round(est.fy * sy, 3),
        "cx": round(est.cx * sx, 3),
        "cy": round(est.cy * sy, 3),
        "depth_mm": base64.b64encode(mm.tobytes()).decode(),
    }


def make_provider(kind: str) -> DepthProvider | None:
    """`da3` (the local model), `stub` (synthetic test double), or `off`."""
    if kind == "off":
        return None
    if kind == "stub":
        from .stub import StubDepthProvider

        return StubDepthProvider()
    if kind == "da3":
        from .da3 import Da3MetricProvider

        return Da3MetricProvider()
    raise ValueError(f"Unknown PLATEWISE_DEPTH value: {kind!r}")
