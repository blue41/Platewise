"""The HTTP side of the Platewise server.

  GET  /api/health                  {"ok": true, "configured": bool}
  POST /api/analyze/{kind}          kind: meal | check | drink | menu
       body {"model"?: str, "text": str, "image"?: {"media_type": str, "data": base64}}
       200  {"answer": "<Claude's JSON answer as text>"}
       4xx/5xx {"error": {"code": "<code>"}}  (codes in claude.STATUS)

Errors carry a code and nothing else: no upstream message, no stack trace.
The browser holds the wording. Bodies and headers are never logged.

Phase 2 (server-side depth) is meant to sit beside this as /api/depth, sharing
the same settings, limits and error shape.
"""

from __future__ import annotations

import base64
import binascii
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

IMAGE_TYPES = {"image/jpeg", "image/png", "image/webp", "image/gif"}

log = logging.getLogger("platewise_api")


def error(code: str, status: int | None = None) -> JSONResponse:
    return JSONResponse({"error": {"code": code}}, status_code=status or claude.STATUS.get(code, 400))


_FROM_SETTINGS: Any = object()


def create_app(settings: Settings | None = None, client: Any = _FROM_SETTINGS, contract: Contract | None = None) -> FastAPI:
    """Builds the app. Tests pass their own settings and a stand-in client (None: not configured)."""
    settings = settings or load_settings()
    contract = contract or load_contract()
    the_client = claude.make_client(settings) if client is _FROM_SETTINGS else client

    app = FastAPI(title="Platewise server", docs_url=None, redoc_url=None, openapi_url=None)
    # No CORS: the web app is served from the same origin (the Vite dev server proxies /api).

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
        return {"ok": True, "configured": the_client is not None}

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
