"""The requests the server makes, generated from the web app's TypeScript core.

contract.json holds each request's system prompt, answer schema and limits. It is
written by `UPDATE_CONTRACT=1 npm test` in web/, so the prompts have one source.
The browser chooses only which request, the model (from an allowlist), the
photo, and the text of the user turn.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from functools import cache
from pathlib import Path

CONTRACT_PATH = Path(__file__).with_name("contract.json")


@dataclass(frozen=True)
class RequestSpec:
    kind: str
    system: str
    schema: dict
    max_tokens: int
    effort: str
    image: bool
    fallbacks: bool
    max_text_chars: int


@dataclass(frozen=True)
class Contract:
    default_model: str
    #: model id -> whether the API can re-run a declined request on another model
    models: dict[str, bool]
    requests: dict[str, RequestSpec]


@cache
def load_contract(path: Path = CONTRACT_PATH) -> Contract:
    raw = json.loads(path.read_text(encoding="utf-8"))
    if raw.get("version") != 1:
        raise ValueError(f"Unknown contract version in {path}")
    requests = {
        kind: RequestSpec(
            kind=kind,
            system=r["system"],
            schema=r["schema"],
            max_tokens=int(r["max_tokens"]),
            effort=r["effort"],
            image=bool(r["image"]),
            fallbacks=bool(r["fallbacks"]),
            max_text_chars=int(r["max_text_chars"]),
        )
        for kind, r in raw["requests"].items()
    }
    models = {m["id"]: bool(m["supports_server_fallback"]) for m in raw["models"]}
    if raw["default_model"] not in models:
        raise ValueError("The default model is not in the model list")
    return Contract(default_model=raw["default_model"], models=models, requests=requests)
