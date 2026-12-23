"""Settings, read from the environment (and a local .env file in development).

The Claude key is only ever read here, from ANTHROPIC_API_KEY. It is passed
straight to the Anthropic client and is never logged, returned or stored.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv

ANTHROPIC_API = "https://api.anthropic.com"


@dataclass(frozen=True)
class Settings:
    api_key: str | None
    #: Where Claude is reached. Only changed for local testing against a stub.
    upstream_url: str
    max_retries: int
    timeout_s: float
    max_body_bytes: int
    #: Server-side depth: "da3" (local model, if installed), "stub" (synthetic, for demos and tests) or "off".
    depth: str = "da3"
    #: Testing only: makes every depth estimate this much slower, to see the timeout fallback.
    depth_test_delay_s: float = 0.0
    #: The API rate limit (hosted/ratelimit.py). Off for local development unless PLATEWISE_RATE_LIMIT=1; the hosted
    #: app always has it on.
    rate_limit: bool = False
    #: A smaller cap for POST /api/depth only (None: max_body_bytes). The hosted app sets it: see hosted/app.py.
    max_depth_body_bytes: int | None = None

    @property
    def configured(self) -> bool:
        return bool(self.api_key)

    def __repr__(self) -> str:  # never show the key, even in a traceback
        return f"Settings(configured={self.configured}, upstream_url={self.upstream_url!r})"


def load_settings(env: dict[str, str] | None = None, env_file: Path | None = None) -> Settings:
    if env is None:
        # A .env beside the backend, if there is one. Real environment variables win.
        load_dotenv(env_file or Path(__file__).resolve().parent.parent / ".env", override=False)
        env = dict(os.environ)
    key = (env.get("ANTHROPIC_API_KEY") or "").strip() or None
    return Settings(
        api_key=key,
        # Deliberately not ANTHROPIC_BASE_URL: a stray value in a shell must not redirect the key.
        upstream_url=(env.get("PLATEWISE_UPSTREAM_URL") or ANTHROPIC_API).rstrip("/"),
        max_retries=int(env.get("PLATEWISE_MAX_RETRIES", "2")),
        timeout_s=float(env.get("PLATEWISE_TIMEOUT_SECONDS", "120")),
        max_body_bytes=int(env.get("PLATEWISE_MAX_BODY_BYTES", str(8 * 1024 * 1024))),
        depth=(env.get("PLATEWISE_DEPTH") or "da3").strip().lower(),
        depth_test_delay_s=float(env.get("PLATEWISE_DEPTH_TEST_DELAY_S") or 0),
        rate_limit=(env.get("PLATEWISE_RATE_LIMIT") or "").strip().lower() in ("1", "true", "yes"),
    )
