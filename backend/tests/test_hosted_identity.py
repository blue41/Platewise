"""The hosted app lets in only Ian's signed Grok Build identity, on every page and every /api call (POST /api/depth and
POST /api/analyze included), and only the relay's key on /relay. Local development has no identity check, as before."""

from __future__ import annotations

import base64
import re
from pathlib import Path
import json
import time

import pytest
from fastapi.testclient import TestClient

from . import hosting_kit as kit
from platewise_api.app import create_app
from platewise_api.depth import DepthService
from platewise_api.hosted.app import NotSet, load
from platewise_api.hosted.auth import HEADER

PAGES = [("GET", "/"), ("GET", "/today"), ("GET", "/assets/app-abc123.js"), ("HEAD", "/"), ("GET", "/api/health")]
CALLS = [("POST", "/api/depth"), ("POST", "/api/analyze/meal"), ("POST", "/api/analyze/drink")]
EVERYTHING = PAGES + CALLS


@pytest.fixture
def app(tmp_path):
    return TestClient(kit.hosted(tmp_path))


def call(client, method, path, headers=None, **kw):
    if method == "POST" and "json" not in kw:
        kw["json"] = kit.depth_body() if path == "/api/depth" else kit.meal_body()
    return client.request(method, path, headers=headers or {}, **kw)


def bad_tokens():
    other = kit.key("k-other")
    k = kit.key()
    t = k.token(kit.claims())
    head, body, sig = t.split(".")
    return {
        "not a token": "ian@example.com",
        "unsigned (alg none)": kit.b64(json.dumps({"alg": "none", "kid": "k1"}).encode()) + "." + body + ".",
        "signed by another key": other.token(kit.claims(), kid="k1"),
        "unknown key id": other.token(kit.claims()),
        "claims changed after signing": head + "." + kit.b64(json.dumps({**kit.claims(), "email": "ian@example.com", "sub": "x"}).encode()) + "." + sig,
        "expired": k.token(kit.claims(exp=time.time() - 120)),
        "for another app": k.token(kit.claims(aud="another_app")),
        "another issuer": k.token(kit.claims(iss="https://evil.example")),
        "old version": k.token(kit.claims(ver=1)),
        "bad signature bytes": head + "." + body + "." + kit.b64(b"\x00" * 256),
    }


@pytest.mark.parametrize("method, path", EVERYTHING)
def test_missing_identity_is_refused_everywhere(app, method, path):
    r = call(app, method, path)
    assert r.status_code == 401
    if path.startswith("/api/"):
        assert r.json() == {"error": {"code": "not_signed_in"}}
    elif method == "GET":
        assert "Sign in with Grok" in r.text and "<div id=root>" not in r.text and "console.log" not in r.text


@pytest.mark.parametrize("method, path", EVERYTHING)
@pytest.mark.parametrize("why", list(bad_tokens()))
def test_invalid_identity_is_refused_everywhere(app, method, path, why):
    r = call(app, method, path, {HEADER: bad_tokens()[why]})
    assert r.status_code == 401, why


def test_a_plain_or_older_header_names_nobody(app):
    for headers in ({"x-cursor-identity": kit.IAN}, {"x-cursor-identity": kit.person()[HEADER]}, {"x-forwarded-email": kit.IAN}):
        assert call(app, "POST", "/api/analyze/meal", headers).status_code == 401


def test_the_identity_given_twice_is_refused(app):
    token = kit.person()[HEADER]
    r = app.post("/api/analyze/meal", json=kit.meal_body(), headers=[(HEADER, token), (HEADER, token)])
    assert r.status_code == 401


@pytest.mark.parametrize("method, path", EVERYTHING)
def test_another_account_is_refused_everywhere(app, method, path):
    r = call(app, method, path, kit.person("someone.else@example.com", sub="user_other"))
    assert r.status_code == 403
    if path.startswith("/api/"):
        assert r.json() == {"error": {"code": "not_allowed"}}


def test_an_unverified_address_is_not_ians(app):
    assert call(app, "POST", "/api/analyze/meal", kit.person(email_verified=False)).status_code == 403


@pytest.mark.parametrize("method, path", PAGES)
def test_ians_account_gets_the_pages(app, method, path):
    r = call(app, method, path, kit.person("IAN@Example.com"))
    assert r.status_code == 200
    assert r.headers["x-content-type-options"] == "nosniff"


def test_pages_are_the_built_web_app(app):
    h = kit.person()
    assert "<div id=root>" in app.get("/", headers=h).text
    assert "<div id=root>" in app.get("/settings", headers=h).text            # the app's own routes
    assert "immutable" in app.get("/assets/app-abc123.js", headers=h).headers["cache-control"]
    assert app.get("/assets/missing.js", headers=h).status_code == 404

def test_no_file_outside_web_dist_is_served(tmp_path):
    (tmp_path / "secret.txt").write_text("not for the browser")
    dist = tmp_path / "dist"
    app = TestClient(kit.hosted(dist))
    for path in ("/../secret.txt", "/..%2fsecret.txt", "/assets/..%2f..%2fsecret.txt", "/%2e%2e/secret.txt"):
        r = app.get(path, headers=kit.person())
        assert "not for the browser" not in r.text, path


def test_ians_account_gets_claude_analysis(tmp_path):
    claude = kit.AnyClient('{"dish": "pasta"}')
    app = TestClient(kit.hosted(tmp_path, client=claude))
    for kind in ("meal", "drink"):
        r = app.post(f"/api/analyze/{kind}", json=kit.meal_body(), headers=kit.person())
        assert r.status_code == 200 and r.json() == {"answer": '{"dish": "pasta"}'}
    assert claude.calls == 2


def test_ians_account_reaches_depth_and_without_a_relay_it_falls_back(app):
    t0 = time.monotonic()
    r = app.post("/api/depth", json=kit.depth_body(), headers=kit.person())
    assert r.status_code == 503 and r.json() == {"error": {"code": "depth_unavailable"}}
    assert time.monotonic() - t0 < 1.0                 # no waiting when the Mac isn't there
    assert app.get("/api/health", headers=kit.person()).json()["depth"] == "unavailable"


def test_a_write_from_another_site_is_refused(app):
    for headers in ({"origin": "https://evil.example"}, {"sec-fetch-site": "cross-site"}):
        assert app.post("/api/analyze/meal", json=kit.meal_body(), headers={**kit.person(), **headers}).status_code == 403
    same = {**kit.person(), "origin": kit.ORIGIN, "sec-fetch-site": "same-origin"}
    assert app.post("/api/analyze/meal", json=kit.meal_body(), headers=same).status_code == 200


def test_only_the_relays_key_reaches_the_relay(app):
    assert app.post("/relay/result", json={"id": "x", "status": 200}, headers=kit.relay_identity()).json() == {"ok": False}
    assert app.post("/relay/result", json={"id": "x", "status": 200}, headers=kit.person()).status_code == 403
    assert app.post("/relay/result", json={"id": "x", "status": 200}, headers=kit.relay_identity("key_other")).status_code == 403
    assert app.post("/relay/result", json={"id": "x", "status": 200}).status_code == 401
    for method, path in EVERYTHING:                     # the relay's key gets no page and no API
        assert call(app, method, path, kit.relay_identity()).status_code == 403


def test_without_an_app_id_nobody_gets_in(tmp_path):
    from platewise_api.hosted.auth import PlatformAuth
    app = TestClient(kit.hosted(tmp_path, auth=PlatformAuth("", kit.ISSUER, get=lambda url: {"keys": [kit.key().jwk()]})))
    assert app.get("/", headers=kit.person()).status_code == 401


def test_local_development_has_no_identity_check():
    local = TestClient(create_app(kit.settings(), client=kit.AnyClient(), depth=DepthService(None)))
    assert local.get("/api/health").status_code == 200
    assert local.post("/api/analyze/meal", json=kit.meal_body()).status_code == 200


def test_hosted_settings_need_every_secret_and_never_a_model():
    with pytest.raises(NotSet) as e:
        load({"ALLOWED_ACCOUNT": kit.IAN})
    assert "RELAY_KEY_ID" in str(e.value) and "ANTHROPIC_API_KEY" in str(e.value) and kit.IAN not in str(e.value)
    with pytest.raises(NotSet):
        load({"ALLOWED_ACCOUNT": kit.IAN, "RELAY_KEY_ID": "k", "APP_ORIGIN": "http://x.example", "ANTHROPIC_API_KEY": "placeholder"})
    settings, _, cfg = load({"ALLOWED_ACCOUNT": kit.IAN, "RELAY_KEY_ID": "k", "APP_ORIGIN": kit.ORIGIN + "/",
                             "ANTHROPIC_API_KEY": "test-placeholder-not-a-key", "PLATEWISE_DEPTH": "da3"})
    assert settings.configured and cfg.origin == kit.ORIGIN and settings.depth == "da3"
    assert "placeholder" not in repr(settings)


def test_the_hosted_app_never_loads_a_depth_model(tmp_path, monkeypatch):
    import platewise_api.app as base
    monkeypatch.setattr(base, "make_provider", lambda kind: pytest.fail("the hosted app must not load a model"))
    app = TestClient(kit.hosted(tmp_path, settings=kit.settings(depth="da3")))
    assert app.get("/api/health", headers=kit.person()).json()["depth"] == "unavailable"


def test_no_key_or_identity_is_sent_to_the_browser(app):
    h = kit.person()
    for r in (app.get("/", headers=h), app.get("/api/health", headers=h), app.post("/api/analyze/meal", json=kit.meal_body(), headers=h)):
        assert "test-placeholder-not-a-key" not in r.text and h[HEADER] not in r.text and "user_ian" not in r.text


WEB_DIST = Path(__file__).resolve().parents[2] / "web" / "built"     # the committed build the function serves


@pytest.mark.skipif(not (WEB_DIST / "index.html").is_file(), reason="web/dist not built (npm run build)")
def test_the_real_web_build_is_served_behind_the_sign_in():
    from platewise_api.hosted.app import HostedConfig, create_hosted_app
    app = TestClient(create_hosted_app(kit.settings(), kit.auth(), HostedConfig(kit.IAN, kit.RELAY_SUB, kit.ORIGIN, WEB_DIST), client=kit.AnyClient()))
    index = app.get("/", headers=kit.person())
    assert index.status_code == 200 and "text/html" in index.headers["content-type"]
    assets = ["/" + a.removeprefix("./").lstrip("/") for a in re.findall(r'(?:src|href)="((?:\./|/)[^"]+)"', index.text)]
    assert any(a.endswith(".js") for a in assets)
    for a in assets:
        r = app.get(a, headers=kit.person())
        assert r.status_code == 200, a
        assert app.get(a).status_code == 401, a                 # and nothing of it without the sign-in
