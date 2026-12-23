"""Who is asking. ONE small adapter: identify(values) gives a person, a key (an automated request) or None, and everything
else in the hosted app asks only this. The same checks as the Sim's hosted/auth.py.

Grok Build signs every request it lets through to a private app: header x-cursor-identity-v2, a short-lived JWT (RS256).
PlatformAuth believes nothing else. It checks, in this order: one such header; alg RS256 and a known key id; the signature,
against the keys the issuer publishes at <issuer>/keys; iss, aud (this app's id), exp, ver 2; and that kind is "person" or
"key". Whatever is missing, odd or wrong: nobody. The older header x-cursor-identity is not read at all, and no plain
header can name anyone.

The platform sets CURSOR_APP_ID and CURSOR_APP_IDENTITY_ISSUER when it publishes the app. Without an app id nobody is let
in. (The tests hand in an adapter or a key set of their own, in code. No setting can turn that on.)

The signature check is RSASSA-PKCS1-v1_5 with SHA-256 (RFC 8017, 8.2.2), with Python's own integers: the one valid padded
block is built and compared whole, so nothing in the signature is parsed. Only public keys are handled here."""
from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import json
import logging
import math
import re
import threading
import time
import urllib.error
import urllib.request
from dataclasses import dataclass

log = logging.getLogger("platewise_api.hosted")
HEADER = "x-cursor-identity-v2"
ISSUER = "https://api.cursor.com/apps/identity"
LEEWAY = 60                        # seconds a clock may be off
KEYS_FOR, KEYS_AGAIN = 3600.0, 30.0      # how long the issuer's keys are kept, and how soon an unknown key id may ask for them again
SHA256_DER = bytes.fromhex("3031300d060960864801650304020105000420")      # DigestInfo: "a SHA-256 hash follows"


@dataclass(frozen=True)
class Identity:
    kind: str          # "person" | "key"
    name: str          # the platform's id of the person or the key (the claim sub)
    email: str = ""    # a person's address, when the platform gives it
    verified: bool = False      # only PlatformAuth sets this, and only after every check: such a caller may be told its own id

    def account(self, allowed: str) -> str:
        """What ALLOWED_ACCOUNT is compared with: the address when it is an address, the id otherwise."""
        return self.email if "@" in allowed else self.name

    def is_account(self, allowed: str) -> bool:
        """Only a person, and only the one allowed account: its address in any case of letters, or its id exactly."""
        allowed = allowed.strip()
        if self.kind != "person" or not allowed:
            return False
        want = allowed.lower() if "@" in allowed else allowed
        got = self.account(allowed)
        return bool(got) and hmac.compare_digest(got.encode(), want.encode())


class Wrong(Exception):
    """Why a token is not believed. For the log: it says what was wrong and never quotes the token."""


def _b64(s: str) -> bytes:
    if not re.fullmatch(r"[A-Za-z0-9_-]+", s):
        raise Wrong("not base64url")
    try:
        return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
    except (binascii.Error, ValueError):
        raise Wrong("not base64url") from None


def _json(s: str) -> dict:
    try:
        d = json.loads(_b64(s))
    except ValueError:
        raise Wrong("not JSON") from None
    if not isinstance(d, dict):
        raise Wrong("not an object")
    return d


def rs256(message: bytes, signature: bytes, n: int, e: int) -> bool:
    size = (n.bit_length() + 7) // 8
    if n.bit_length() < 2048 or e < 3 or e % 2 == 0 or len(signature) != size:
        return False
    s = int.from_bytes(signature, "big")
    if s >= n:
        return False
    tail = b"\x00" + SHA256_DER + hashlib.sha256(message).digest()
    want = b"\x00\x01" + b"\xff" * (size - 2 - len(tail)) + tail
    return hmac.compare_digest(pow(s, e, n).to_bytes(size, "big"), want)


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


def fetch(url: str) -> dict:
    with urllib.request.build_opener(_NoRedirect).open(urllib.request.Request(url, headers={"Accept": "application/json", "User-Agent": "platewise-hosted"}), timeout=5) as r:
        return json.loads(r.read(200_000))


class PlatformAuth:
    def __init__(self, app_id: str, issuer: str = "", get=fetch, clock=time.time):
        self.app_id, self.issuer, self._get, self._clock = app_id.strip(), (issuer or ISSUER).strip().rstrip("/"), get, clock
        self._keys: dict[str, tuple[int, int]] = {}      # a cache of public keys: empty after a start, and fetched then
        self._at = self._tried = float("-inf")
        self._lock = threading.Lock()
        if not self.app_id or not self.issuer.startswith("https://"):
            log.error("CURSOR_APP_ID is not set, or the issuer is not https: nobody can sign in")

    def identify(self, given: list[str]) -> Identity | None:
        """The values of every x-cursor-identity-v2 header on the request (Starlette: request.headers.getlist(HEADER))."""
        if not given:
            return None
        try:
            if len(given) != 1:
                raise Wrong("given twice")
            return self._read(given[0])
        except Wrong as e:
            log.warning("identity refused: %s", e)
            return None

    def _read(self, token: str) -> Identity:
        if not self.app_id or not self.issuer.startswith("https://"):
            raise Wrong("this app has no id")
        parts = token.strip().split(".")
        if len(parts) != 3 or len(token) > 16_000:
            raise Wrong("not a signed token")
        head = _json(parts[0])
        if head.get("alg") != "RS256" or "crit" in head:
            raise Wrong("not RS256")
        kid = head.get("kid")
        if not isinstance(kid, str) or not kid:
            raise Wrong("no key id")
        key = self._key(kid)
        if key is None:
            raise Wrong("unknown key id")
        if not rs256(f"{parts[0]}.{parts[1]}".encode(), _b64(parts[2]), *key):
            raise Wrong("bad signature")
        c, now = _json(parts[1]), self._clock()
        if c.get("iss") != self.issuer:
            raise Wrong("another issuer")
        if c.get("aud") not in (self.app_id, [self.app_id]):
            raise Wrong("for another app")
        number = lambda v: type(v) in (int, float) and math.isfinite(v)
        if not number(c.get("exp")) or now >= c["exp"] + LEEWAY:
            raise Wrong("expired")
        if any(k in c and (not number(c[k]) or c[k] > now + LEEWAY) for k in ("nbf", "iat")):
            raise Wrong("not valid yet")
        if type(c.get("ver")) is not int or c["ver"] != 2:
            raise Wrong("another version")
        if c.get("kind") not in ("person", "key"):
            raise Wrong("neither a person nor a key")
        sub, email = c.get("sub"), c.get("email")
        if not isinstance(sub, str) or not sub or len(sub) > 300:
            raise Wrong("no subject")
        good = c["kind"] == "person" and isinstance(email, str) and c.get("email_verified") is not False
        return Identity(c["kind"], sub, email.strip().lower()[:300] if good else "", verified=True)

    def _key(self, kid: str) -> tuple[int, int] | None:
        with self._lock:
            now = self._clock()
            if (kid not in self._keys or now - self._at > KEYS_FOR) and now - self._tried > KEYS_AGAIN:
                self._tried = now
                try:
                    self._keys, self._at = self._parse(self._get(self.issuer + "/keys")), now
                except (OSError, ValueError, TypeError, KeyError, AttributeError, Wrong, urllib.error.URLError) as e:
                    log.error("the issuer's keys could not be fetched: %s", type(e).__name__)
                    if now - self._at > 24 * KEYS_FOR:
                        self._keys = {}
            return self._keys.get(kid)

    @staticmethod
    def _parse(d: dict) -> dict[str, tuple[int, int]]:
        out = {}
        for k in d["keys"]:
            if k.get("kty") == "RSA" and k.get("alg", "RS256") == "RS256" and k.get("use", "sig") == "sig" and isinstance(k.get("kid"), str):
                out[k["kid"]] = (int.from_bytes(_b64(k["n"]), "big"), int.from_bytes(_b64(k["e"]), "big"))
        return out
