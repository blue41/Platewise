"""Makes one Claude request for the app and turns every failure into a short code.

Only the code reaches the browser, which has the wording for it. Nothing from
the request or the reply is logged: only the request kind, model, outcome,
time taken and Anthropic's request id.
"""

from __future__ import annotations

import logging
import time
from dataclasses import dataclass
from typing import Any, Protocol

import anthropic

from .config import Settings
from .contract import RequestSpec

log = logging.getLogger("platewise_api")

FALLBACK_BETA = "server-side-fallback-2026-07-01"

#: Error code -> HTTP status the server answers with.
STATUS = {
    "not_configured": 503,
    "invalid_request": 400,
    "too_large": 413,
    "rate_limited": 429,
    "busy": 503,
    "server_problem": 502,
    "refused": 422,
    "cut_off": 502,
    "unreadable": 502,
    "timeout": 504,
}


class AnalysisFailed(Exception):
    """A request that didn't produce an answer. `code` is one of STATUS."""

    def __init__(self, code: str):
        super().__init__(code)
        assert code in STATUS, code
        self.code = code

    @property
    def status(self) -> int:
        return STATUS[self.code]


@dataclass(frozen=True)
class Image:
    media_type: str
    data: str


class Messages(Protocol):
    """The two SDK calls used, so tests can stand in for the client."""

    async def create(self, **params: Any) -> Any: ...


class Client(Protocol):
    messages: Messages

    @property
    def beta(self) -> Any: ...


def make_client(settings: Settings) -> anthropic.AsyncAnthropic | None:
    """The Anthropic client, or None when no key is set.

    The key and base URL are passed explicitly, so neither environment variables
    such as ANTHROPIC_BASE_URL nor a signed-in `ant` profile on the machine are used.
    """
    if not settings.api_key:
        return None
    return anthropic.AsyncAnthropic(
        api_key=settings.api_key,
        base_url=settings.upstream_url,
        max_retries=settings.max_retries,
        timeout=settings.timeout_s,
    )


def _about_fallbacks(error: anthropic.BadRequestError) -> bool:
    message = str(getattr(error, "message", "") or "").lower()
    return "anthropic-beta" in message or "fallback" in message


def _code_for(error: Exception) -> str:
    if isinstance(error, anthropic.APITimeoutError):
        return "timeout"
    if isinstance(error, anthropic.APIConnectionError):
        return "busy"
    if isinstance(error, anthropic.RateLimitError):
        return "rate_limited"
    if isinstance(error, anthropic.APIStatusError):
        status = error.status_code
        if status == 413:
            return "too_large"
        if status == 400:
            return "invalid_request"
        if status >= 500 or status == 529:
            return "busy"
        # 401, 402, 403, 404: something about the server's key or model, not the photo.
        return "server_problem"
    return "server_problem"


async def run(client: Client | None, spec: RequestSpec, model: str, supports_fallback: bool, text: str, image: Image | None) -> str:
    """Sends one request and returns Claude's answer text (JSON, per the spec's schema)."""
    if client is None:
        raise AnalysisFailed("not_configured")
    content: list[dict[str, Any]] = []
    if image is not None:
        content.append({"type": "image", "source": {"type": "base64", "media_type": image.media_type, "data": image.data}})
    content.append({"type": "text", "text": text})
    params: dict[str, Any] = {
        "model": model,
        "max_tokens": spec.max_tokens,
        "system": spec.system,
        "output_config": {"effort": spec.effort, "format": {"type": "json_schema", "schema": spec.schema}},
        "messages": [{"role": "user", "content": content}],
    }
    started = time.monotonic()
    outcome = "ok"
    request_id = None
    try:
        try:
            if spec.fallbacks and supports_fallback:
                # If a safety classifier declines, the API re-runs the request on its
                # recommended fallback model inside the same call.
                try:
                    message = await client.beta.messages.create(**params, betas=[FALLBACK_BETA], fallbacks="default")
                except anthropic.BadRequestError as e:
                    # The beta isn't enabled for every organisation; the request works without it.
                    if not _about_fallbacks(e):
                        raise
                    message = await client.messages.create(**params)
            else:
                message = await client.messages.create(**params)
        except anthropic.APIError as e:
            outcome = _code_for(e)
            request_id = getattr(e, "request_id", None)
            raise AnalysisFailed(outcome) from None
        request_id = getattr(message, "_request_id", None)
        if message.stop_reason == "refusal":
            outcome = "refused"
            raise AnalysisFailed(outcome)
        if message.stop_reason == "max_tokens":
            outcome = "cut_off"
            raise AnalysisFailed(outcome)
        # Thinking and fallback blocks can come first; the answer is the last text block.
        texts = [b.text for b in message.content if getattr(b, "type", None) == "text"]
        if not texts:
            outcome = "unreadable"
            raise AnalysisFailed(outcome)
        return texts[-1]
    finally:
        log.info(
            "analysis kind=%s model=%s outcome=%s ms=%d request_id=%s",
            spec.kind, model, outcome, (time.monotonic() - started) * 1000, request_id,
        )
