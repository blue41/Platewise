"""A clearly labelled test double: synthetic depth, no model.

It pretends every photo shows a table seen from about 40 cm at a 30 degree
tilt with a mound of food 4 cm high in the middle. It is used by the tests and,
when PLATEWISE_DEPTH=stub, for local demos without the model runtime. It must
never be presented as a real measurement.
"""

from __future__ import annotations

import math
import time

import numpy as np

from .base import DepthEstimate, focal_pixels

STUB_NAME = "stub (synthetic depth, not a model)"


class StubDepthProvider:
    name = STUB_NAME

    def __init__(self, delay_s: float = 0.0, scale: float = 1.0, fail: bool = False, size: int = 256):
        self.delay_s = delay_s
        self.scale = scale
        self.fail = fail
        self.size = size
        self.loaded = False

    def load(self) -> None:
        self.loaded = True

    def estimate(self, rgb: np.ndarray, focal_35mm: float) -> DepthEstimate:
        if self.delay_s:
            time.sleep(self.delay_s)
        if self.fail:
            raise RuntimeError("stub failure")
        h0, w0 = rgb.shape[:2]
        s = self.size / max(h0, w0)
        w, h = max(16, round(w0 * s)), max(16, round(h0 * s))
        f = focal_pixels(focal_35mm, w, h)
        return DepthEstimate(depth_m=synthetic_scene(w, h, f) * self.scale, fx=f, fy=f, cx=w / 2, cy=h / 2)


def synthetic_scene(w: int, h: int, f: float, distance: float = 0.40, tilt_deg: float = 30.0,
                    mound_radius: float = 0.08, mound_height: float = 0.04) -> np.ndarray:
    """Depth (m) of a tilted table plane with a smooth mound at the image centre."""
    t = math.radians(tilt_deg)
    # Table plane through (0, 0, distance) with normal tilted about the x axis.
    n = np.array([0.0, -math.sin(t), -math.cos(t)])
    d = -float(n @ np.array([0.0, 0.0, distance]))
    xs, ys = np.meshgrid((np.arange(w) - w / 2) / f, (np.arange(h) - h / 2) / f)
    rays = np.stack([xs, ys, np.ones_like(xs)], axis=-1)
    nr = (rays * n).sum(axis=-1)
    z = -d / nr
    # Raise points near the centre of the table towards the camera.
    points = rays * z[..., None]
    centre = np.array([0.0, 0.0, distance])
    r = np.linalg.norm(points - centre, axis=-1)
    lift = mound_height * np.clip(1 - (r / mound_radius) ** 2, 0, None)
    # Moving dz along a ray changes the height above the table by -nr * dz.
    return (z + lift / nr).astype(np.float32)
