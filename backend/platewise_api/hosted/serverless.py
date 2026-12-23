"""The hosted app on a serverless Python host, as with the Sim: api/index.py exposes `app`, an ASGI callable.

The host starts a copy for a request and may stop it right after, and may run several copies at once. So a copy keeps
nothing between requests but its settings and the issuer's public keys: the relay's jobs, its presence and the rate
counters are in Postgres (DATABASE_URL, set up by cursor-app.json's {"database": "postgres"}). See pgstore.py.

The first request of a copy builds the app. Until every Secret is set, or without a database, every request gets 503
and nobody gets in; the log names what is missing, never a value."""
from __future__ import annotations

import json
import logging
import threading

from .app import NotSet, create_hosted_app, load

log = logging.getLogger("platewise_api.hosted")


def build():
    settings, auth, cfg = load()
    if not cfg.database_url:
        raise NotSet("Missing: DATABASE_URL (the serverless route keeps the relay's state in Postgres)")
    return create_hosted_app(settings, auth, cfg)


class LazyApp:
    def __init__(self, make=build):
        self._make, self._app, self._lock = make, None, threading.Lock()

    async def __call__(self, scope, receive, send):
        if scope["type"] == "lifespan":           # (nothing to start: the app is built at its first request)
            while True:
                message = await receive()
                if message["type"] == "lifespan.startup":
                    await send({"type": "lifespan.startup.complete"})
                elif message["type"] == "lifespan.shutdown":
                    return await send({"type": "lifespan.shutdown.complete"})
        try:
            with self._lock:
                if self._app is None:
                    self._app = self._make()
        except Exception as e:
            log.error("not started: %s", e if isinstance(e, NotSet) else type(e).__name__)
            if scope["type"] != "http":
                return
            data = json.dumps({"error": {"code": "not_ready"}}).encode()
            await send({"type": "http.response.start", "status": 503,
                        "headers": [(b"content-type", b"application/json"), (b"content-length", str(len(data)).encode()), (b"cache-control", b"no-store")]})
            return await send({"type": "http.response.body", "body": data})
        await self._app(scope, receive, send)


app = LazyApp()
