"""Test helpers for the hosted app and the relay: an RSA key made when the tests run (never in a file), tokens signed
with it the way Grok Build signs them, a stand-in for the platform, and real servers on this Mac's loopback address.
The signing helper follows the Sim's tests/rsa_keys.py."""

from __future__ import annotations

import base64
import hashlib
import io
import json
import secrets
import socket
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import uvicorn
from PIL import Image

from platewise_api.config import Settings
from platewise_api.hosted.app import HostedConfig, create_hosted_app
from platewise_api.hosted.auth import HEADER, SHA256_DER, PlatformAuth

APP_ID, ISSUER = "app_platewise_test", "https://identity.example.test"
IAN = "ian@example.com"              # a stand-in address: the real account is a secret of the hosted app
RELAY_SUB = "key_relay_test"
RELAY_KEY = "test-relay-api-key-not-real"
ORIGIN = "https://platewise.example.test"


def b64(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def _prime(bits: int) -> int:
    small = [p for p in range(3, 2000, 2) if all(p % q for q in range(3, int(p ** 0.5) + 1, 2))]
    while True:
        n = secrets.randbits(bits) | (3 << (bits - 2)) | 1
        if all(n % p for p in small) and (n - 1) % 65537:
            d, r = n - 1, 0
            while d % 2 == 0:
                d, r = d // 2, r + 1
            for _ in range(8):
                x = pow(secrets.randbelow(n - 3) + 2, d, n)
                if x in (1, n - 1):
                    continue
                for _ in range(r - 1):
                    x = x * x % n
                    if x == n - 1:
                        break
                else:
                    break
            else:
                return n


class Key:
    def __init__(self, kid: str, bits: int = 2048):
        p, q = _prime(bits // 2), _prime(bits // 2)
        self.kid, self.n, self.e, self.d = kid, p * q, 65537, pow(65537, -1, (p - 1) * (q - 1))

    def jwk(self) -> dict:
        return {"kty": "RSA", "alg": "RS256", "use": "sig", "kid": self.kid,
                "n": b64(self.n.to_bytes((self.n.bit_length() + 7) // 8, "big")), "e": b64(self.e.to_bytes(3, "big"))}

    def sign(self, message: bytes) -> bytes:
        size = (self.n.bit_length() + 7) // 8
        t = SHA256_DER + hashlib.sha256(message).digest()
        return pow(int.from_bytes(b"\x00\x01" + b"\xff" * (size - 3 - len(t)) + b"\x00" + t, "big"), self.d, self.n).to_bytes(size, "big")

    def token(self, claims: dict, **head) -> str:
        m = b64(json.dumps({"alg": "RS256", "typ": "JWT", "kid": self.kid, **head}).encode()) + "." + b64(json.dumps(claims).encode())
        return m + "." + b64(self.sign(m.encode()))


_KEYS: dict[str, Key] = {}


def key(kid: str = "k1") -> Key:
    if kid not in _KEYS:
        _KEYS[kid] = Key(kid)
    return _KEYS[kid]


def claims(**over) -> dict:
    now = time.time()
    base = {"iss": ISSUER, "aud": APP_ID, "exp": now + 300, "iat": now, "ver": 2, "kind": "person", "sub": "user_ian",
            "email": IAN, "email_verified": True}
    base.update(over)
    return {k: v for k, v in base.items() if v is not None}


def person(email: str = IAN, **over) -> dict:
    return {HEADER: key().token(claims(email=email, **over))}


def relay_identity(sub: str = RELAY_SUB) -> dict:
    return {HEADER: key().token(claims(kind="key", sub=sub, email=None, email_verified=None))}


def auth() -> PlatformAuth:
    return PlatformAuth(APP_ID, ISSUER, get=lambda url: {"keys": [key().jwk()]})


def settings(**over) -> Settings:
    base = dict(api_key="test-placeholder-not-a-key", upstream_url="http://127.0.0.1:9", max_retries=0, timeout_s=5.0,
                max_body_bytes=8_000_000, depth="off")
    base.update(over)
    return Settings(**base)


class AnyClient:
    """Stands in for anthropic.AsyncAnthropic: every call answers the same, and nothing reaches the network."""

    def __init__(self, text: str = '{"ok": true}'):
        async def create(**params):
            self.calls += 1
            return SimpleNamespace(content=[SimpleNamespace(type="text", text=text)], stop_reason="end_turn", _request_id="req_1")
        self.calls = 0
        self.messages = SimpleNamespace(create=create)
        self.beta = SimpleNamespace(messages=SimpleNamespace(create=create))


def web_dist(tmp: Path) -> Path:
    (tmp / "assets").mkdir(parents=True, exist_ok=True)
    (tmp / "index.html").write_text("<!doctype html><title>Platewise</title><div id=root></div>")
    (tmp / "assets" / "app-abc123.js").write_text("console.log('platewise')")
    return tmp


def hosted(tmp: Path, **kw):
    """A hosted app with test keys, a stand-in Claude and a stand-in web build."""
    return create_hosted_app(kw.pop("settings", settings()), kw.pop("auth", auth()), HostedConfig(IAN, RELAY_SUB, ORIGIN, web_dist(tmp)),
                             client=kw.pop("client", AnyClient()), **kw)


def jpeg_b64(w: int = 320, h: int = 240) -> str:
    out = io.BytesIO()
    Image.fromarray(np.full((h, w, 3), (150, 120, 90), np.uint8)).save(out, "JPEG")
    return base64.b64encode(out.getvalue()).decode()


def depth_body() -> dict:
    return {"image": {"media_type": "image/jpeg", "data": jpeg_b64()}, "focal_35mm": 26}


def meal_body() -> dict:
    png = base64.b64encode(png_bytes()).decode()
    return {"model": "claude-opus-5-5", "text": "Analyse this photo of a meal.", "image": {"media_type": "image/png", "data": png}}


def png_bytes() -> bytes:
    out = io.BytesIO()
    Image.new("RGB", (8, 8), (200, 100, 50)).save(out, "PNG")
    return out.getvalue()


class Platform:
    """Stands in for Grok Build in front of the hosted app: the relay's API key (x-cursor-app-token) becomes a signed
    identity of kind "key", as the platform does. Any other x-cursor-app-token is dropped, so it names nobody."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            headers = [(k, v) for k, v in scope["headers"] if k != b"x-cursor-app-token"]
            given = dict(scope["headers"]).get(b"x-cursor-app-token")
            if given == RELAY_KEY.encode():
                headers.append((HEADER.encode(), relay_identity()[HEADER].encode()))
            scope = {**scope, "headers": headers}
        await self.app(scope, receive, send)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Server:
    """A real uvicorn server on 127.0.0.1, in a thread."""

    def __init__(self, app, port: int | None = None):
        self.port = port or free_port()
        self.server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=self.port, log_level="warning", lifespan="off"))
        self.thread = threading.Thread(target=self.server.run, daemon=True)

    def __enter__(self):
        self.thread.start()
        deadline = time.monotonic() + 10
        while not self.server.started:
            if time.monotonic() > deadline:
                raise RuntimeError("test server did not start")
            time.sleep(0.02)
        return self

    def __exit__(self, *exc):
        self.server.should_exit = True
        self.thread.join(10)

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}"
