"""A rate limit on the API: token buckets per caller and per kind of call, in memory.

The hosted app keys them by the signed-in account; a local server, when one turns it on, by the client address.
Over the limit, a call gets 429 {"error": {"code": "rate_limited"}}: the web app shows "Too many photos at once", and a
depth call simply falls back to the visual estimate.
"""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass


@dataclass(frozen=True)
class Rule:
    burst: int            # calls allowed at once
    per_minute: float     # calls added back each minute


#: Analyses cost Claude tokens: a short burst (a meal and a re-take), then 20 a minute, and 300 a day.
#: Depth is free but holds the Mac's one model slot: 60 a minute.
DEFAULT_RULES = {
    "analyze": (Rule(burst=10, per_minute=20), Rule(burst=300, per_minute=300 / 1440)),
    "depth": (Rule(burst=20, per_minute=60),),
    "other": (Rule(burst=120, per_minute=240),),
}


def group(method: str, path: str) -> str | None:
    """Which limit a request counts against; None for requests that aren't limited (pages, the relay)."""
    if not path.startswith("/api/"):
        return None
    if method == "POST" and path.startswith("/api/analyze/"):
        return "analyze"
    if method == "POST" and path == "/api/depth":
        return "depth"
    return "other"


class Limiter:
    def __init__(self, rules: dict[str, tuple[Rule, ...]] | None = None, clock=time.monotonic, max_callers: int = 10_000):
        self.rules = rules or DEFAULT_RULES
        self._clock = clock
        self._buckets: dict[tuple[str, str], list[list[float]]] = {}
        self._lock = threading.Lock()
        self._max = max_callers

    def allow(self, caller: str, kind: str) -> bool:
        """Takes one call from every bucket of this kind, or none if any is empty."""
        rules = self.rules.get(kind)
        if not rules:
            return True
        now = self._clock()
        with self._lock:
            if len(self._buckets) > self._max:
                self._buckets.clear()       # a flood of callers must not grow memory without bound
            buckets = self._buckets.get((caller, kind)) or [[float(r.burst), now] for r in rules]
            allowed, self._buckets[(caller, kind)] = take(rules, buckets, now)
            return allowed


def take(rules: tuple[Rule, ...], buckets: list[list[float]], now: float) -> tuple[bool, list[list[float]]]:
    """The bucket math, on its own so the Postgres limiter (pgstore.py) counts exactly the same way.
    buckets: [level, at] per rule. Returns (allowed, the buckets after)."""
    if len(buckets) != len(rules):
        buckets = [[float(r.burst), now] for r in rules]
    levels = [min(float(r.burst), level + max(0.0, now - at) * r.per_minute / 60) for r, (level, at) in zip(rules, buckets)]
    if any(level < 1 for level in levels):
        return False, [[level, now] for level in levels]
    return True, [[level - 1, now] for level in levels]
