"""The hosted Platewise: the built web app and /api from one origin, as a private Grok Build app.

  every request         must carry Grok Build's signed identity (x-cursor-identity-v2), checked by auth.py
    nobody / bad token     401   (pages: a sign-in note; /api and /relay: {"error": {"code": "not_signed_in"}})
    another person         403   ("not_allowed")
    ALLOWED_ACCOUNT        the pages, the files of web/dist and /api/* (a write also needs this origin)
    the relay's key        POST /relay/next and POST /relay/result, and nothing else
  /api/analyze/*        Claude, called from here with the key in this app's secrets (ANTHROPIC_API_KEY)
  /api/depth            the Mac mini's model, through the relay; never a model here
  shared state          with DATABASE_URL (the serverless route, api/index.py): Postgres, shared by every copy (pgstore.py);
                        without it: one process's memory (relay_hub.py, ratelimit.py)
  rate limit            per account, always on

Local development is unchanged: `uvicorn --factory platewise_api.app:app` has no identity check, as before.
"""

from __future__ import annotations

import asyncio
import dataclasses
import hmac
import inspect
import json
import re
import logging
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from fastapi import FastAPI, Request
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, Response

from ..app import _FROM_SETTINGS, create_app, error
from ..config import Settings, load_settings
from ..contract import Contract
from .auth import HEADER, PlatformAuth
from .ratelimit import Limiter
from .relay_hub import RelayDepth, RelayHub

log = logging.getLogger("platewise_api.hosted")

RELAY_PATHS = ("/relay/next", "/relay/result")
MAX_RESULT_BYTES = 2 * 1024 * 1024            # one depth frame is about 130 KB
#: Request caps when hosted, under a serverless host's 4.5 MB request body limit. The web app uploads a depth photo at
#: 768 px, JPEG 0.85 (about 85 KB for a real photo, 0.57 MB for the worst case, noise), and an analysis photo at 1568 px,
#: JPEG 0.8 (worst case 2.1 MB). Anything over these is refused with too_large: a depth request then falls back.
HOSTED_MAX_BODY_BYTES = 4 * 1024 * 1024
HOSTED_MAX_DEPTH_BYTES = 1536 * 1024
RELAY_ID = re.compile(r"[0-9a-f]{1,32}")
#: The built web app the hosted function serves: web/built, committed to git (npm run build:hosted), because the host
#: publishes from the repository and runs no web build (see HOSTING.md). PLATEWISE_WEB_DIST points elsewhere, e.g. at
#: web/dist while developing.
WEB_DIST = Path(__file__).resolve().parents[3] / "web" / "built"
NEEDS = ("ALLOWED_ACCOUNT", "RELAY_KEY_ID", "APP_ORIGIN", "ANTHROPIC_API_KEY")
SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "same-origin",
    "X-Frame-Options": "DENY",
    "Content-Security-Policy": "frame-ancestors 'none'",
    "Cross-Origin-Opener-Policy": "same-origin",
    "Cross-Origin-Resource-Policy": "same-origin",
    "Strict-Transport-Security": "max-age=31536000",
}


@dataclass(frozen=True)
class HostedConfig:
    allowed_account: str      # the one account that may use the app: its address, or its sub
    relay_key_id: str         # the sub of the relay's Grok Build API key (its id, not the key)
    origin: str               # https://<the app>, no path
    web_dist: Path = WEB_DIST
    database_url: str = ""    # Postgres: relay state and rate counters shared by every copy (the serverless route)


class NotSet(Exception):
    """Which settings are missing or wrong. Names only, never a value."""


def _refuse(status: int, path: str, why: str) -> Response:
    if path.startswith(("/api/", "/relay/")):
        return JSONResponse({"error": {"code": "not_signed_in" if status == 401 else "not_allowed"}}, status_code=status,
                            headers={"Cache-Control": "no-store", **SECURITY_HEADERS})
    text = "Sign in with Grok to use Platewise." if status == 401 else why
    page = f"<!doctype html><meta charset=utf-8><title>Platewise</title><p style='font:16px system-ui;margin:40px'>{text}</p>"
    return HTMLResponse(page, status_code=status, headers={"Cache-Control": "no-store", **SECURITY_HEADERS})


def _cross_site(request: Request, origin: str) -> bool:
    """A write from another site: its Origin is not this app's, or the browser says it came from elsewhere."""
    given = request.headers.get("origin")
    if given is not None and given.rstrip("/") != origin:
        return True
    return request.headers.get("sec-fetch-site", "same-origin") not in ("same-origin", "none")


class IdentityCheck:
    """Grok Build's signed identity on every request, as plain ASGI middleware (so the relay's long poll still sees the
    relay hang up). Puts the caller in scope["state"]["caller"] for the rate limit."""

    def __init__(self, app, auth: Any, cfg: HostedConfig):
        self.app, self.auth, self.cfg, self.origin = app, auth, cfg, cfg.origin.rstrip("/")

    async def __call__(self, scope, receive, send):
        if scope["type"] == "lifespan":
            return await self.app(scope, receive, send)
        if scope["type"] != "http":
            return await send({"type": "websocket.close", "code": 1008})     # (no websockets here)
        request = Request(scope)
        path, cfg = scope["path"], self.cfg
        who = self.auth.identify(request.headers.getlist(HEADER))
        if who is None:
            return await _refuse(401, path, "")(scope, receive, send)
        state = scope.setdefault("state", {})
        if who.kind == "key":
            if not cfg.relay_key_id or not hmac.compare_digest(who.name.encode(), cfg.relay_key_id.encode()):
                return await _refuse(403, path, "This key isn't allowed.")(scope, receive, send)
            if scope["method"] != "POST" or path not in RELAY_PATHS:
                return await _refuse(403, path, "A key can't use the app.")(scope, receive, send)
            state["caller"] = "relay"
            return await self.app(scope, receive, send)
        if path.startswith("/relay/"):
            return await _refuse(403, path, "Only the Mac's relay may use this address.")(scope, receive, send)
        if not who.is_account(cfg.allowed_account):
            return await _refuse(403, path, "This account isn't invited to Platewise.")(scope, receive, send)
        if scope["method"] not in ("GET", "HEAD") and _cross_site(request, self.origin):
            return await _refuse(403, path, "That request came from another site.")(scope, receive, send)
        state["caller"] = "account:" + who.account(cfg.allowed_account)

        async def send_with_headers(message):
            if message["type"] == "http.response.start":
                have = {k.lower() for k, _ in message.get("headers", [])}
                message = {**message, "headers": [*message.get("headers", []),
                           *[(k.lower().encode(), v.encode()) for k, v in SECURITY_HEADERS.items() if k.lower().encode() not in have]]}
            await send(message)

        await self.app(scope, receive, send_with_headers)


def create_hosted_app(settings: Settings, auth: Any, cfg: HostedConfig, client: Any = _FROM_SETTINGS,
                      hub: RelayHub | None = None, limiter: Limiter | None = None, contract: Contract | None = None) -> FastAPI:
    """auth: anything with identify(values) -> Identity | None (PlatformAuth in production, tests hand in their own keys)."""
    settings = dataclasses.replace(settings, max_body_bytes=min(settings.max_body_bytes, HOSTED_MAX_BODY_BYTES),
                                   max_depth_body_bytes=HOSTED_MAX_DEPTH_BYTES)
    if cfg.database_url:          # separate copies: everything they share is in Postgres
        from .pgstore import PgHub, PgLimiter, PgStore
        store = PgStore(cfg.database_url)
        hub, limiter = hub or PgHub(store), limiter or PgLimiter(store)
    hub = hub or RelayHub()
    app = create_app(settings, client=client, contract=contract, depth=RelayDepth(hub), limiter=limiter or Limiter())
    app.state.hub = hub

    app.add_middleware(IdentityCheck, auth=auth, cfg=cfg)      # added last, so it runs first, before the rate limit

    # ---- the relay (the Mac mini) ------------------------------------------------------------------------------
    @app.post("/relay/next")
    async def relay_next(request: Request):
        """The long poll. Ended as soon as the relay hangs up, so a dead relay's poll can't take a job."""
        try:
            given = json.loads(await request.body() or b"{}").get("relay")
        except (ValueError, AttributeError):
            given = None
        relay = given if isinstance(given, str) and RELAY_ID.fullmatch(given) else "relay"
        poll = asyncio.ensure_future(hub.next(relay=relay))
        try:
            while not poll.done():
                await asyncio.wait({poll}, timeout=0.5)
                if not poll.done() and await request.is_disconnected():
                    poll.cancel()
                    return Response(status_code=499)
            return {"job": poll.result()}
        finally:
            if not poll.done():
                poll.cancel()

    @app.post("/relay/result")
    async def relay_result(request: Request):
        raw = await request.body()
        if len(raw) > MAX_RESULT_BYTES:
            return error("too_large", 413)
        try:
            d = json.loads(raw)
        except ValueError:
            return error("invalid_request")
        if not isinstance(d, dict) or type(d.get("status")) is not int:
            return error("invalid_request")
        ok = hub.deliver(d.get("id"), d["status"], d.get("body"))
        return {"ok": await ok if inspect.isawaitable(ok) else ok}

    # ---- the web app (web/dist, built by `npm run build`) ------------------------------------------------------
    dist = cfg.web_dist.resolve()

    @app.api_route("/{path:path}", methods=["GET", "HEAD"], include_in_schema=False)
    async def page(path: str):
        if path.startswith(("api/", "relay/")):
            return error("not_found", 404)
        index = dist / "index.html"
        if not index.is_file():
            return HTMLResponse("The web app isn't built yet: run npm run build:hosted in web/.", status_code=503)
        wanted = (dist / path).resolve() if path else index
        if wanted.is_file() and wanted.is_relative_to(dist):
            cache = "public, max-age=31536000, immutable" if path.startswith("assets/") else "no-cache"
            return FileResponse(wanted, headers={"Cache-Control": cache})
        if "." in path.rsplit("/", 1)[-1]:
            return error("not_found", 404)          # a missing file, not a page
        return FileResponse(index, headers={"Cache-Control": "no-cache"})

    return app


def load(env: dict[str, str] | None = None) -> tuple[Settings, PlatformAuth, HostedConfig]:
    """From the platform's Secrets. Raises NotSet naming what's missing; never prints a value."""
    env = dict(os.environ) if env is None else env
    values = {n: (env.get(n) or "").strip() for n in NEEDS}
    missing = [n for n, v in values.items() if not v]
    if missing:
        raise NotSet("Missing: " + ", ".join(missing))
    origin = values["APP_ORIGIN"].rstrip("/")
    if not origin.startswith("https://"):
        raise NotSet("APP_ORIGIN must start with https://.")
    settings = load_settings({k: v for k, v in env.items() if k != "PLATEWISE_DEPTH"})  # (no model here, whatever is set)
    auth = PlatformAuth(env.get("CURSOR_APP_ID") or "", env.get("CURSOR_APP_IDENTITY_ISSUER") or "")   # (both set by the platform)
    dist = Path(env["PLATEWISE_WEB_DIST"]) if env.get("PLATEWISE_WEB_DIST") else WEB_DIST
    database = (env.get("DATABASE_URL") or "").strip()
    if database and not database.startswith(("postgres://", "postgresql://")):
        raise NotSet("DATABASE_URL must be a postgresql:// address.")
    return settings, auth, HostedConfig(values["ALLOWED_ACCOUNT"], values["RELAY_KEY_ID"], origin, dist, database)


def app() -> FastAPI:
    """Factory for uvicorn: `uvicorn --factory platewise_api.hosted.app:app --workers 1`."""
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    settings, auth, cfg = load()
    return create_hosted_app(settings, auth, cfg)
