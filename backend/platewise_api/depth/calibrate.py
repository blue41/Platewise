"""Scale-reference calibration.

Monocular metric depth gets the overall scale roughly right but can be off by
10-30%. When the user marks a reference of known size (a bank card, a coin, the
plate, any object) on the photo, this finds that object around the tap,
measures its longest extent in 3D from the depth map, and rescales the whole
map so the object comes out at its real size.

The object is found by growing a region of similar colour from the tap. It is
deliberately conservative: if the region is implausibly small or large, runs
off the photo, or gives a scale far from 1, the depth is left as it was.
"""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from .base import DepthEstimate

MIN_SCALE, MAX_SCALE = 0.6, 1.0 / 0.6
MIN_AREA, MAX_AREA = 0.0005, 0.5


@dataclass(frozen=True)
class Calibration:
    applied: bool
    scale: float | None = None
    #: Why it wasn't applied (for logs and tests; not shown to people).
    reason: str = ""


def _blur(img: np.ndarray) -> np.ndarray:
    p = np.pad(img, ((1, 1), (1, 1), (0, 0)), mode="edge")
    return sum(p[dy:dy + img.shape[0], dx:dx + img.shape[1]] for dy in range(3) for dx in range(3)) / 9.0


def _grow(similar: np.ndarray, seed: tuple[int, int]) -> np.ndarray:
    mask = np.zeros_like(similar)
    mask[seed] = True
    for _ in range(similar.shape[0] + similar.shape[1]):
        grown = mask.copy()
        grown[1:] |= mask[:-1]
        grown[:-1] |= mask[1:]
        grown[:, 1:] |= mask[:, :-1]
        grown[:, :-1] |= mask[:, 1:]
        grown &= similar
        grown[seed] = True
        if (grown == mask).all():
            break
        mask = grown
    return mask


def find_reference(rgb: np.ndarray, at: tuple[float, float], tolerance: float = 32.0) -> np.ndarray:
    """Pixels of the object around the tap (x, y in 0-1), as a boolean mask."""
    h, w = rgb.shape[:2]
    img = _blur(rgb.astype(np.float32))
    sx = int(round(min(max(at[0], 0.0), 1.0) * (w - 1)))
    sy = int(round(min(max(at[1], 0.0), 1.0) * (h - 1)))
    window = img[max(0, sy - 2):sy + 3, max(0, sx - 2):sx + 3].reshape(-1, 3)
    seed_colour = np.median(window, axis=0)
    similar = np.linalg.norm(img - seed_colour, axis=-1) < tolerance
    return _grow(similar, (sy, sx))


def measure_extent(mask: np.ndarray, est: DepthEstimate) -> float | None:
    """Longest extent of the masked object in metres, from its 3D points."""
    ys, xs = np.nonzero(mask)
    z = est.depth_m[ys, xs]
    ok = np.isfinite(z) & (z > 0)
    if ok.sum() < 30:
        return None
    xs, ys, z = xs[ok], ys[ok], z[ok]
    points = np.stack([(xs - est.cx) / est.fx * z, (ys - est.cy) / est.fy * z, z], axis=1)
    centred = points - points.mean(axis=0)
    axis = np.linalg.svd(centred, full_matrices=False)[2][0]
    projection = (centred * axis).sum(axis=1)
    low, high = np.percentile(projection, [1, 99])
    return float((high - low) / 0.98)


def calibrate(rgb: np.ndarray, est: DepthEstimate, at: tuple[float, float], size_m: float) -> Calibration:
    """Scale factor that makes the reference its real size. `rgb` must match the depth grid."""
    if rgb.shape[:2] != est.depth_m.shape:
        raise ValueError("rgb and depth must be the same size")
    mask = find_reference(rgb, at)
    area = mask.mean()
    if not MIN_AREA <= area <= MAX_AREA:
        return Calibration(False, reason=f"reference region covers {area:.1%} of the photo")
    if mask[0].any() or mask[-1].any() or mask[:, 0].any() or mask[:, -1].any():
        return Calibration(False, reason="reference runs off the edge of the photo")
    extent = measure_extent(mask, est)
    if not extent:
        return Calibration(False, reason="no depth on the reference")
    scale = size_m / extent
    if not MIN_SCALE <= scale <= MAX_SCALE:
        return Calibration(False, reason=f"scale {scale:.2f} is out of range")
    return Calibration(True, scale=round(scale, 4))
