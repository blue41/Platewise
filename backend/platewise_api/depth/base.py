"""The interface every depth provider implements."""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Protocol

import numpy as np

#: A typical phone main camera (about 24-26 mm in 35 mm terms) when the photo has no EXIF.
DEFAULT_FOCAL_35MM = 26.0
#: The diagonal of a 35 mm frame, which "35 mm equivalent" focal lengths refer to.
FULL_FRAME_DIAGONAL_MM = math.hypot(36.0, 24.0)


def focal_pixels(focal_35mm: float, width: int, height: int) -> float:
    """Focal length in pixels for an uncropped image of this size."""
    return focal_35mm * math.hypot(width, height) / FULL_FRAME_DIAGONAL_MM


@dataclass(frozen=True)
class DepthEstimate:
    """Metric depth for one photo, with the pinhole intrinsics of the same grid."""

    #: Distance along the optical axis in metres, shape (height, width); NaN or <= 0 means no reading.
    depth_m: np.ndarray
    fx: float
    fy: float
    cx: float
    cy: float

    @property
    def width(self) -> int:
        return int(self.depth_m.shape[1])

    @property
    def height(self) -> int:
        return int(self.depth_m.shape[0])


class DepthUnavailable(Exception):
    """The provider can't run here (not installed, no weights, still loading)."""


class DepthProvider(Protocol):
    """A metric depth model. Implementations must be safe to call from one worker thread at a time."""

    #: For logs only; never sent to the browser.
    name: str

    def load(self) -> None:
        """Loads and warms the model. May take a while; called once, off the request path."""

    def estimate(self, rgb: np.ndarray, focal_35mm: float) -> DepthEstimate:
        """Metric depth for an RGB image (uint8, H x W x 3). Raises on failure."""
