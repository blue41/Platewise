"""Server-side metric depth for photos without LiDAR.

The browser uploads a photo; a depth provider estimates metric depth; an
optional scale reference calibrates it; the browser turns the depth map into
portion measurements with the same code it uses for on-device depth
(web/src/core/depth.ts). Providers are pluggable (see base.DepthProvider).
"""

from .base import DepthEstimate, DepthProvider, DepthUnavailable
from .service import DepthService, DepthFailed

__all__ = ["DepthEstimate", "DepthProvider", "DepthUnavailable", "DepthService", "DepthFailed"]
