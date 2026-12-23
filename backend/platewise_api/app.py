"""The HTTP side of the Platewise server.

  GET  /api/health                  {"ok": true, "configured": bool, "depth": "ready" | "loading" | "off" | "unavailable"}
  POST /api/analyze/{kind}          kind: meal | check | drink | menu
       body {"model"?: str, "text": str, "image"?: {"media_type": str, "data": base64}}
       200  {"answer": "<Claude's JSON answer as text>"}
       4xx/5xx {"error": {"code": "<code>"}}  (codes in claude.STATUS)

  POST /api/depth
       body {"image": {...}, "focal_35mm"?: number, "reference"?: {"size_cm": number, "at": {"x": 0-1, "y": 0-1}}}
       200  {"frame": {width, height, fx, fy, cx, cy, depth_mm: base64 uint16 LE}, "calibration": {...}, "ms": int}
       Errors are depth_* codes; the web app then sizes portions from the photo alone.

Errors carry a code and nothing else: no upstream message, no stack trace.
The browser holds the wording. Bodies and headers are never logged.

"""

from __future__ import annotations

import base64
import binascii
import inspect
import json
import logging
from typing import Any

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

from . import claude
from .config import Settings, load_settings
from .contract import Contract, load_contract
from .depth import DepthFailed, DepthService
from .depth.service import Reference, make_provider
from .hosted import ratelimit
from .hosted.ratelimit import Limiter

IMAGE_TYPES = {"image/jpeg", "image/png", "image/webp", "image/gif"}

log = logging.getLogger("platewise_api")


def error(code: str, status: int | None = None) -> JSONResponse:
    return JSONResponse({"error": {"code": code}}, status_code=status or claude.STATUS.get(code, 400))


_FROM_SETTINGS: Any = object()


class RateLimit:
    """The API rate limit, as plain ASGI middleware (so a long poll still sees its caller hang up)."""

    def __init__(self, app, limiter: Limiter):
        self.app, self.limiter = app, limiter

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            kind = ratelimit.group(scope["method"], scope["path"])
            # The hosted app's identity check puts the signed-in account here; locally, the client's address.
            caller = scope.get("state", {}).get("caller") or (scope.get("client") or ("?",))[0]
            allowed = True if kind is None else self.limiter.allow(caller, kind)
            if inspect.isawaitable(allowed):        # (the Postgres limiter of the serverless app)
                allowed = await allowed
            if not allowed:
                log.warning("rate limited kind=%s", kind)
                return await error("rate_limited", 429)(scope, receive, send)
        await self.app(scope, receive, send)


def create_app(settings: Settings | None = None, client: Any = _FROM_SETTINGS, contract: Contract | None = None,
               depth: Any = None, limiter: Limiter | None = None) -> FastAPI:
    """Builds the app. Tests pass their own settings, a stand-in client (None: not configured) and depth service.

    depth: a DepthService (the model on this machine) or anything with the same .state and .estimate(), such as the
    hosted app's RelayDepth. limiter: the API rate limit; by default on only when settings.rate_limit is set."""
    settings = settings or load_settings()
    contract = contract or load_contract()
    the_client = claude.make_client(settings) if client is _FROM_SETTINGS else client
    if depth is None:
        depth = DepthService(make_provider(settings.depth), test_delay_s=settings.depth_test_delay_s)
        depth.start()

    app = FastAPI(title="Platewise server", docs_url=None, redoc_url=None, openapi_url=None)
    # No CORS: the web app is served from the same origin (the Vite dev server proxies /api).

    if limiter is None and settings.rate_limit:
        limiter = Limiter()
    if limiter is not None:
        app.add_middleware(RateLimit, limiter=limiter)

    @app.exception_handler(StarletteHTTPException)
    async def http_error(_: Request, exc: StarletteHTTPException):
        return error("invalid_request" if exc.status_code != 404 else "not_found", exc.status_code)

    @app.exception_handler(RequestValidationError)
    async def validation_error(_: Request, __: RequestValidationError):
        return error("invalid_request", 400)

    @app.exception_handler(Exception)
    async def unexpected(_: Request, exc: Exception):
        # Logged by type only: the message could quote the request.
        log.error("unexpected error type=%s", type(exc).__name__)
        return error("server_problem", 500)

    @app.get("/api/health")
    async def health():
        current = getattr(depth, "current_state", None)       # (the hosted app asks the relay's shared state)
        return {"ok": True, "configured": the_client is not None, "depth": await current() if current else depth.state}

    async def read_json(request: Request, limit: int | None = None) -> dict | JSONResponse:
        limit = limit or settings.max_body_bytes
        declared = request.headers.get("content-length")
        if declared and declared.isdigit() and int(declared) > limit:
            return error("too_large")
        raw = await request.body()
        if len(raw) > limit:
            return error("too_large")
        try:
            body = json.loads(raw)
        except ValueError:
            return error("invalid_request")
        return body if isinstance(body, dict) else error("invalid_request")

    def read_image(raw_image: Any) -> tuple[claude.Image, bytes] | None:
        if not isinstance(raw_image, dict) or set(raw_image) != {"media_type", "data"}:
            return None
        media_type, data = raw_image["media_type"], raw_image["data"]
        if media_type not in IMAGE_TYPES or not isinstance(data, str) or not data:
            return None
        try:
            decoded = base64.b64decode(data, validate=True)
        except (binascii.Error, ValueError):
            return None
        return claude.Image(media_type=media_type, data=data), decoded

    @app.post("/api/depth")
    async def depth_map(request: Request):
        body = await read_json(request, settings.max_depth_body_bytes or settings.max_body_bytes)
        if isinstance(body, JSONResponse):
            return body
        if set(body) - {"image", "focal_35mm", "reference"}:
            return error("invalid_request")
        image = read_image(body.get("image"))
        if image is None:
            return error("invalid_request")
        focal = body.get("focal_35mm")
        if focal is not None and (not isinstance(focal, (int, float)) or isinstance(focal, bool) or not 8 <= focal <= 300):
            return error("invalid_request")
        reference = None
        raw_ref = body.get("reference")
        if raw_ref is not None:
            try:
                size, at = raw_ref["size_cm"], raw_ref["at"]
                x, y = float(at["x"]), float(at["y"])
                if set(raw_ref) != {"size_cm", "at"} or not (0.3 <= float(size) <= 100) or not (0 <= x <= 1 and 0 <= y <= 1):
                    raise ValueError
                reference = Reference(size_m=float(size) / 100, at=(x, y))
            except (KeyError, TypeError, ValueError):
                return error("invalid_request")
        try:
            return await depth.estimate(image[1], float(focal) if focal is not None else None, reference)
        except DepthFailed as failure:
            return error(failure.code, failure.status)

    @app.post("/api/analyze/{kind}")
    async def analyze(kind: str, request: Request):
        spec = contract.requests.get(kind)
        if spec is None:
            return error("not_found", 404)

        # Size first, before reading or parsing anything.
        declared = request.headers.get("content-length")
        if declared and declared.isdigit() and int(declared) > settings.max_body_bytes:
            return error("too_large")
        raw = await request.body()
        if len(raw) > settings.max_body_bytes:
            return error("too_large")
        try:
            body: Any = json.loads(raw)
        except ValueError:
            return error("invalid_request")
        if not isinstance(body, dict) or set(body) - {"model", "text", "image"}:
            return error("invalid_request")

        model = body.get("model") or contract.default_model
        if not isinstance(model, str) or model not in contract.models:
            return error("invalid_request")

        text = body.get("text")
        if not isinstance(text, str) or not text.strip() or len(text) > spec.max_text_chars:
            return error("invalid_request")

        image = None
        raw_image = body.get("image")
        if spec.image:
            if not isinstance(raw_image, dict) or set(raw_image) != {"media_type", "data"}:
                return error("invalid_request")
            media_type, data = raw_image["media_type"], raw_image["data"]
            if media_type not in IMAGE_TYPES or not isinstance(data, str) or not data:
                return error("invalid_request")
            try:
                base64.b64decode(data, validate=True)
            except (binascii.Error, ValueError):
                return error("invalid_request")
            image = claude.Image(media_type=media_type, data=data)
        elif raw_image is not None:
            return error("invalid_request")

        try:
            answer = await claude.run(the_client, spec, model, contract.models[model], text, image)
        except claude.AnalysisFailed as failure:
            return error(failure.code)
        return {"answer": answer}

    return app


def app() -> FastAPI:
    """Factory for uvicorn: `uvicorn --factory platewise_api.app:app`."""
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    return create_app()
