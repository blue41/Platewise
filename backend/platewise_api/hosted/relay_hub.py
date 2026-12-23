"""Depth for the hosted app, from the Mac mini, through its outbound relay.

The model stays on the Mac mini's Apple GPU. The hosted app never loads it (on a CPU one estimate takes about 8 s, past
the browser's 5 s). The relay on the Mac opens a connection out to this app and keeps one long poll waiting:

  POST /relay/next     waits up to POLL_WAIT_S for a depth job; answered the moment one arrives, so pickup is immediate
                       (not Sim's 2 s poll). Empty answer when nothing came: the relay asks again at once.
  POST /relay/result   the Mac's answer for one job

A browser's POST /api/depth becomes one job. It waits for the answer for at most DEADLINE_S, under the browser's 5 s.
When no relay has asked for work in the last SEEN_FOR_S, a job fails at once with depth_unavailable. When a relay was
seen but has no poll open right now, a job waits only PICKUP_GRACE_S for one (a live relay re-polls within milliseconds);
a poll whose relay hung up is ended within a second (relay_next in app.py). Either way the web app then sizes the portion
from the photo alone, and Claude's analysis (made here) carries on as usual.

RelayHub keeps everything in this process's memory: for one long-lived server process (the container route, and the
tests). The serverless route, where separate copies answer, uses pgstore.PgHub, with the same interface (see HOSTING.md).
"""

from __future__ import annotations

import asyncio
import base64
import logging
import time
import uuid
from typing import Any

from ..depth.service import STATUS as DEPTH_STATUS, DepthFailed, Reference

log = logging.getLogger("platewise_api.hosted")

DEADLINE_S = 4.5        # the hosted app's whole wait for one estimate: under the browser's 5 s
POLL_WAIT_S = 25.0      # how long one /relay/next waits before an empty answer
SEEN_FOR_S = 5.0        # a relay is "up" while a poll is waiting, or one ended this recently
PICKUP_GRACE_S = 1.0    # with no poll open, how long a job waits for the relay's next one before falling back
FRAME_KEYS = {"width", "height", "fx", "fy", "cx", "cy", "depth_mm"}


def media_type(image: bytes) -> str:
    """The image type from its first bytes (the depth route has already checked it is one of these)."""
    if image[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if image[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if image[:4] == b"RIFF" and image[8:12] == b"WEBP":
        return "image/webp"
    if image[:4] == b"GIF8":
        return "image/gif"
    return "image/jpeg"


class RelayHub:
    """Hands depth jobs to the relay's waiting long poll and the answers back to the waiting browser request."""

    def __init__(self, deadline_s: float = DEADLINE_S, poll_wait_s: float = POLL_WAIT_S, seen_for_s: float = SEEN_FOR_S,
                 pickup_grace_s: float = PICKUP_GRACE_S, clock=time.monotonic):
        self.deadline_s, self.poll_wait_s, self.seen_for_s, self.pickup_grace_s, self._clock = deadline_s, poll_wait_s, seen_for_s, pickup_grace_s, clock
        self._jobs: asyncio.Queue | None = None
        self._waiting: dict[str, asyncio.Future] = {}
        self._picked: dict[str, asyncio.Event] = {}
        self.polls_open = 0
        self.last_seen = float("-inf")

    @property
    def jobs(self) -> asyncio.Queue:
        if self._jobs is None:
            self._jobs = asyncio.Queue()
        return self._jobs

    @property
    def connected(self) -> bool:
        return self.polls_open > 0 or self._clock() - self.last_seen < self.seen_for_s

    async def is_connected(self) -> bool:
        """The interface the Postgres hub (pgstore.PgHub) shares: there, it is a query."""
        return self.connected

    async def run(self, job: dict) -> dict:
        """One job, end to end. The relay's answer {status, body}, or DepthFailed."""
        if not self.connected:
            raise DepthFailed("depth_unavailable")
        jid, started = uuid.uuid4().hex, self._clock()
        answer = asyncio.get_running_loop().create_future()
        picked = asyncio.Event()
        self._waiting[jid], self._picked[jid] = answer, picked
        no_poll_open = self.polls_open == 0
        await self.jobs.put({"id": jid, "at": started, "job": job})
        try:
            if no_poll_open:
                try:
                    await asyncio.wait_for(picked.wait(), min(self.pickup_grace_s, self.deadline_s))
                except TimeoutError:
                    raise DepthFailed("depth_unavailable") from None
            try:
                return await asyncio.wait_for(answer, max(0.0, self.deadline_s - (self._clock() - started)))
            except TimeoutError:
                raise DepthFailed("depth_timeout") from None
        finally:
            self._waiting.pop(jid, None)
            self._picked.pop(jid, None)

    async def next(self, wait_s: float | None = None, relay: str = "relay") -> dict | None:
        """The relay's long poll: the next job that is still wanted, or None after wait_s."""
        self.polls_open += 1
        self.last_seen = self._clock()
        try:
            end = self._clock() + (self.poll_wait_s if wait_s is None else wait_s)
            while (left := end - self._clock()) > 0:
                try:
                    item = await asyncio.wait_for(self.jobs.get(), left)
                except TimeoutError:
                    return None
                waited = self._clock() - item["at"]
                if item["id"] in self._waiting and waited < self.deadline_s:     # skip jobs whose browser has given up
                    self._picked[item["id"]].set()
                    return {"id": item["id"], "left_ms": round((self.deadline_s - waited) * 1000), **item["job"]}
            return None
        finally:
            self.polls_open -= 1
            self.last_seen = self._clock()

    def deliver(self, jid: Any, status: Any, body: Any) -> bool:
        answer = self._waiting.get(jid) if isinstance(jid, str) else None
        if answer is None or answer.done():
            return False
        answer.set_result({"status": status, "body": body})
        return True


def _valid_frame(body: Any) -> bool:
    if not isinstance(body, dict) or not isinstance(body.get("frame"), dict) or not isinstance(body.get("calibration"), dict):
        return False
    frame = body["frame"]
    return set(frame) == FRAME_KEYS and isinstance(frame["depth_mm"], str) and all(
        isinstance(frame[k], (int, float)) and not isinstance(frame[k], bool) for k in FRAME_KEYS - {"depth_mm"})


class RelayDepth:
    """Stands in for DepthService in the hosted app: same .state and .estimate(), answered by the Mac through the hub."""

    def __init__(self, hub):         # a RelayHub (one process) or a pgstore.PgHub (copies sharing Postgres)
        self.hub = hub

    @property
    def state(self) -> str:
        return "ready" if self.hub.connected else "unavailable"

    async def current_state(self) -> str:
        return "ready" if await self.hub.is_connected() else "unavailable"

    async def estimate(self, image: bytes, focal_35mm: float | None, reference: Reference | None) -> dict:
        started = time.monotonic()
        outcome = "ok"
        try:
            job = {"image": {"media_type": media_type(image), "data": base64.b64encode(image).decode()}}
            if focal_35mm is not None:
                job["focal_35mm"] = focal_35mm
            if reference is not None:
                job["reference"] = {"size_cm": reference.size_m * 100, "at": {"x": reference.at[0], "y": reference.at[1]}}
            answer = await self.hub.run(job)
            status, body = answer.get("status"), answer.get("body")
            if status == 200 and _valid_frame(body):
                return {"frame": body["frame"], "calibration": body["calibration"], "ms": round((time.monotonic() - started) * 1000)}
            code = body.get("error", {}).get("code") if isinstance(body, dict) and isinstance(body.get("error"), dict) else None
            raise DepthFailed(code if code in DEPTH_STATUS and code != "invalid_request" else "depth_failed")
        except DepthFailed as e:
            outcome = e.code
            raise
        finally:
            log.info("relay depth outcome=%s ms=%d", outcome, (time.monotonic() - started) * 1000)
