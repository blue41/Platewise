"""The hosted app the way the live Sim runs: separate copies (a serverless host starts them as it likes) that share the
relay's jobs, its presence and the rate counters through Postgres. On a real, throwaway Postgres in a folder in /tmp,
reached over a unix socket only (no network). Also: the serverless entry (api/index.py), the deploy files, and the
request-size caps under the host's 4.5 MB request body limit."""

from __future__ import annotations

import asyncio
import base64
import importlib.util
import io
import json
import shutil
import socket as _socket
import subprocess
import tempfile
import threading
import time
from pathlib import Path

import httpx
import numpy as np
import pytest
from fastapi.testclient import TestClient
from PIL import Image

from platewise_api.depth import DepthService
from platewise_api.depth.stub import StubDepthProvider
from platewise_api.app import create_app
from platewise_api.hosted import app as hosted_app
from platewise_api.hosted import serverless
from platewise_api.hosted.app import HOSTED_MAX_BODY_BYTES, HOSTED_MAX_DEPTH_BYTES, HostedConfig, create_hosted_app
from platewise_api.hosted.pgstore import PgHub, PgLimiter, PgStore
from platewise_api.hosted.ratelimit import Rule
from platewise_api.relay import relay as relay_mod
from platewise_api.relay.relay import HostClient, Relay

from . import hosting_kit as kit

ROOT = Path(__file__).resolve().parents[2]
PG_BIN = next((p for p in (Path(shutil.which("initdb") or "/nowhere").parent, Path("/opt/homebrew/bin")) if (p / "initdb").exists() and (p / "pg_ctl").exists()), None)


@pytest.fixture(scope="module")
def database():
    """A throwaway Postgres: its own folder, a unix socket in it, no TCP at all. Stopped and deleted afterwards."""
    if PG_BIN is None:
        pytest.skip("no Postgres on this machine")
    folder = Path(tempfile.mkdtemp(prefix="pwpg", dir="/tmp"))      # (a short path: unix socket paths are limited)
    try:
        subprocess.run([PG_BIN / "initdb", "-D", folder / "data", "-U", "test", "--auth=trust", "-E", "UTF8"], check=True, capture_output=True)
        subprocess.run([PG_BIN / "pg_ctl", "-D", folder / "data", "-l", folder / "log", "-w", "start",
                        "-o", f"-c listen_addresses='' -c unix_socket_directories={folder} -c fsync=off"], check=True, capture_output=True)
        yield f"postgresql:///postgres?host={folder}&user=test"
    finally:
        subprocess.run([PG_BIN / "pg_ctl", "-D", folder / "data", "-m", "immediate", "-w", "stop"], capture_output=True)
        shutil.rmtree(folder, ignore_errors=True)


@pytest.fixture
def db(database):
    """The same database for every copy in a test, emptied before each test."""
    import psycopg
    store = PgStore(database)

    async def empty():
        conn = await store.connect()
        await conn.execute("TRUNCATE pw_relay_jobs, pw_relay_presence, pw_rate")
        await conn.close()
    asyncio.run(empty())
    with psycopg.connect(database, autocommit=True) as c:
        assert c.execute("SHOW listen_addresses").fetchone()[0] == ""          # no network: a unix socket only
    return database


def copy(tmp, database, hub=None, limiter=None, claude=None):
    """One copy of the hosted app, as the serverless host would start it: its own objects, only the database shared."""
    store = PgStore(database)
    hub = hub or PgHub(store, poll_wait_s=1.0)          # (short, so the test servers shut down quickly)
    cfg = HostedConfig(kit.IAN, kit.RELAY_SUB, kit.ORIGIN, kit.web_dist(Path(tmp)), database)
    return create_hosted_app(kit.settings(), kit.auth(), cfg, client=claude or kit.AnyClient('{"dish": "soup"}'), hub=hub, limiter=limiter)


def mac_server():
    svc = DepthService(StubDepthProvider())
    svc.start(background=False)
    return kit.Server(create_app(kit.settings(), client=None, depth=svc))


def start_relay(url, monkeypatch, mac_port):
    monkeypatch.setattr(relay_mod, "PLAIN_HTTP_HOSTS", ("127.0.0.1",))
    monkeypatch.setattr(relay_mod, "LOCAL_PORT", mac_port)
    relay = Relay(HostClient(url, kit.RELAY_KEY))
    threading.Thread(target=relay.run, daemon=True).start()
    return relay


def wait_until(check, seconds=5.0, what="condition"):
    deadline = time.monotonic() + seconds
    while not check():
        assert time.monotonic() < deadline, f"timed out waiting for {what}"
        time.sleep(0.02)


def depth(url):
    sent = time.monotonic()
    r = httpx.post(url + "/api/depth", json=kit.depth_body(), headers=kit.person(), timeout=10)
    return r, sent, time.monotonic() - sent


def health(url):
    return httpx.get(url + "/api/health", headers=kit.person(), timeout=10).json()["depth"]


# ---- two copies sharing the relay's state ----------------------------------------------------------------------------

def test_two_copies_share_the_relay_the_poll_in_one_the_photo_in_the_other(tmp_path, db, monkeypatch):
    with mac_server() as mac, kit.Server(kit.Platform(copy(tmp_path / "a", db))) as a, kit.Server(kit.Platform(copy(tmp_path / "b", db))) as b:
        assert health(b.url) == "unavailable"
        relay = start_relay(a.url, monkeypatch, mac.port)                   # the relay's long poll lands in copy A
        wait_until(lambda: health(b.url) == "ready", what="copy B to see the relay polling copy A")
        for n in range(3):                                                  # the browser's photo lands in copy B
            r, sent, took = depth(b.url)
            assert r.status_code == 200, r.text
            assert set(r.json()["frame"]) == {"width", "height", "fx", "fy", "cx", "cy", "depth_mm"}
            picked = relay.picked[n][1] - sent
            assert picked < 0.5, f"picked up after {picked:.2f} s"             # woken by NOTIFY, not Sim's 2 s poll
            assert took < 2.0, f"took {took:.2f} s"
        r, _, took = depth(a.url)                                           # and the other way round
        assert r.status_code == 200 and took < 2.0
        relay.stop()


def test_a_job_is_taken_once_when_two_relays_poll_two_copies(tmp_path, db, monkeypatch):
    with mac_server() as mac, kit.Server(kit.Platform(copy(tmp_path / "a", db))) as a, kit.Server(kit.Platform(copy(tmp_path / "b", db))) as b:
        r1, r2 = start_relay(a.url, monkeypatch, mac.port), start_relay(b.url, monkeypatch, mac.port)
        wait_until(lambda: health(a.url) == "ready")
        time.sleep(0.3)
        out = []
        threads = [threading.Thread(target=lambda u=u: out.append(depth(u))) for u in (a.url, b.url, a.url, b.url)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        assert all(r.status_code in (200, 503) for r, _, _ in out) and any(r.status_code == 200 for r, _, _ in out)
        ids = [jid for jid, _ in r1.picked + r2.picked]
        assert len(ids) == len(set(ids)) == 4                               # every job picked up, none twice
        r1.stop(), r2.stop()


def test_no_relay_falls_back_at_once_in_every_copy_and_claude_still_answers(tmp_path, db):
    with kit.Server(kit.Platform(copy(tmp_path / "a", db))) as a:
        r, _, took = depth(a.url)
        assert r.status_code == 503 and r.json() == {"error": {"code": "depth_unavailable"}} and took < 1.0
        a_ = httpx.post(a.url + "/api/analyze/meal", json=kit.meal_body(), headers=kit.person(), timeout=10)
        assert a_.status_code == 200 and a_.json() == {"answer": '{"dish": "soup"}'}


def test_a_relay_that_dies_in_one_copy_falls_back_in_another_within_about_a_second(tmp_path, db, monkeypatch):
    with kit.Server(kit.Platform(copy(tmp_path / "a", db))) as a, kit.Server(kit.Platform(copy(tmp_path / "b", db))) as b:
        c = _socket.create_connection(("127.0.0.1", a.port))
        c.sendall((f"POST /relay/next HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\n"
                   f"x-cursor-app-token: {kit.RELAY_KEY}\r\nContent-Length: 2\r\n\r\n{{}}").encode())
        wait_until(lambda: health(b.url) == "ready", what="the poll to be seen")
        c.close()                                                           # the relay dies mid-poll
        time.sleep(1.2)                                                     # its poll ends (it was 1 s long here)
        r, _, took = depth(b.url)
        assert r.status_code == 503 and r.json()["error"]["code"] == "depth_unavailable" and took < 2.0


def test_the_mac_too_slow_times_out_under_5_s_across_copies(tmp_path, db, monkeypatch):
    svc = DepthService(StubDepthProvider(delay_s=2.5))
    svc.start(background=False)
    with kit.Server(create_app(kit.settings(), client=None, depth=svc)) as mac, \
            kit.Server(kit.Platform(copy(tmp_path / "a", db, hub=PgHub(PgStore(db), deadline_s=1.0, poll_wait_s=1.0)))) as a, \
            kit.Server(kit.Platform(copy(tmp_path / "b", db, hub=PgHub(PgStore(db), deadline_s=1.0, poll_wait_s=1.0)))) as b:
        relay = start_relay(a.url, monkeypatch, mac.port)
        wait_until(lambda: health(b.url) == "ready")
        r, _, took = depth(b.url)
        assert r.status_code == 504 and r.json()["error"]["code"] == "depth_timeout" and took < 2.0
        relay.stop()


def test_the_rate_limit_is_shared_by_every_copy(tmp_path, db):
    rules = {"analyze": (Rule(burst=2, per_minute=0.001),)}
    claude = kit.AnyClient()
    a = TestClient(copy(tmp_path / "a", db, limiter=PgLimiter(PgStore(db), rules), claude=claude))
    b = TestClient(copy(tmp_path / "b", db, limiter=PgLimiter(PgStore(db), rules), claude=claude))
    post = lambda c: c.post("/api/analyze/meal", json=kit.meal_body(), headers=kit.person()).status_code
    assert [post(a), post(b), post(a), post(b)] == [200, 200, 429, 429]
    assert claude.calls == 2


def test_the_rate_limit_counts_by_the_databases_clock_and_refills(db):
    async def go():
        limits = PgLimiter(PgStore(db), {"depth": (Rule(burst=1, per_minute=600),)})      # one back every 0.1 s
        assert await limits.allow("ian", "depth") and not await limits.allow("ian", "depth")
        await asyncio.sleep(0.15)
        assert await limits.allow("ian", "depth")
        assert await limits.allow("someone", "depth") and await limits.allow("ian", "unlimited-kind")
    asyncio.run(go())


def test_the_hub_wakes_a_waiting_poll_the_moment_a_job_is_stored(db):
    async def go():
        a, b = PgHub(PgStore(db), poll_wait_s=5), PgHub(PgStore(db), poll_wait_s=5)     # two copies
        poll = asyncio.create_task(a.next())
        for _ in range(100):
            if await b.is_connected():
                break
            await asyncio.sleep(0.02)
        job = asyncio.create_task(b.run({"image": {"media_type": "image/jpeg", "data": "x"}}))
        t0 = time.monotonic()
        got = await poll
        assert time.monotonic() - t0 < 0.3 and got["image"]["data"] == "x" and got["left_ms"] > 4000
        assert await a.deliver(got["id"], 200, {"ok": 1}) and not await b.deliver(got["id"], 200, {})
        assert (await job) == {"status": 200, "body": {"ok": 1}}
    asyncio.run(go())


def test_jobs_leave_no_rows_behind(db):
    async def go():
        hub = PgHub(PgStore(db), poll_wait_s=0.5)
        poll = asyncio.create_task(hub.next())
        await asyncio.sleep(0.2)
        job = asyncio.create_task(hub.run({"image": {}}))
        got = await poll
        await hub.deliver(got["id"], 200, {"frame": {}})
        await job
        conn = await hub.store.connect()
        n = await (await conn.execute("SELECT count(*) FROM pw_relay_jobs")).fetchone()
        await conn.close()
        assert n[0] == 0                                    # the photo is not kept in the database
    asyncio.run(go())


# ---- the serverless entry ---------------------------------------------------------------------------------------------

def env_for(db, tmp):
    return {"ALLOWED_ACCOUNT": kit.IAN, "RELAY_KEY_ID": kit.RELAY_SUB, "APP_ORIGIN": kit.ORIGIN, "ANTHROPIC_API_KEY": "test-placeholder-not-a-key",
            "DATABASE_URL": db, "PLATEWISE_WEB_DIST": str(kit.web_dist(Path(tmp))), "CURSOR_APP_ID": kit.APP_ID, "CURSOR_APP_IDENTITY_ISSUER": kit.ISSUER}


class FreshCopies:
    """An ASGI app that answers every request in a copy of the serverless app that has just started."""

    def __init__(self):
        self.made = 0

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            self.made += 1
        await serverless.LazyApp()(scope, receive, send)


def test_every_request_in_a_fresh_copy_still_works_end_to_end(tmp_path, db, monkeypatch):
    for k, v in env_for(db, tmp_path).items():
        monkeypatch.setenv(k, v)
    monkeypatch.setattr(hosted_app, "PlatformAuth", lambda app_id, issuer: kit.auth() if (app_id, issuer) == (kit.APP_ID, kit.ISSUER) else None)
    monkeypatch.setattr(serverless, "create_hosted_app", lambda s, a, c, **kw: create_hosted_app(s, a, c, client=kit.AnyClient(), hub=PgHub(PgStore(c.database_url), poll_wait_s=1.0)))
    fresh = FreshCopies()
    with mac_server() as mac, kit.Server(kit.Platform(fresh)) as host:
        assert httpx.get(host.url + "/").status_code == 401                          # the sign-in, from the very first request
        page = httpx.get(host.url + "/", headers=kit.person())
        assert page.status_code == 200 and "<div id=root>" in page.text
        relay = start_relay(host.url, monkeypatch, mac.port)
        wait_until(lambda: health(host.url) == "ready")
        r, sent, took = depth(host.url)
        assert r.status_code == 200 and took < 2.0 and relay.picked[0][1] - sent < 0.5
        a = httpx.post(host.url + "/api/analyze/meal", json=kit.meal_body(), headers=kit.person(), timeout=10)
        assert a.status_code == 200
        relay.stop()
    assert fresh.made >= 6


def test_the_serverless_entry_lets_nobody_in_until_it_is_set_up(tmp_path, db, monkeypatch):
    env = env_for(db, tmp_path)
    for missing in ("DATABASE_URL", "ALLOWED_ACCOUNT", "ANTHROPIC_API_KEY"):
        for k, v in env.items():
            monkeypatch.setenv(k, v)
        monkeypatch.delenv(missing)
        r = TestClient(serverless.LazyApp()).get("/", headers=kit.person())
        assert r.status_code == 503 and r.json() == {"error": {"code": "not_ready"}}, missing
        assert "placeholder" not in r.text and db not in r.text


def test_api_index_is_the_serverless_app():
    spec = importlib.util.spec_from_file_location("api_index", ROOT / "api" / "index.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    assert isinstance(module.app, serverless.LazyApp)


def test_the_deploy_files_match_the_live_sims():
    vercel = json.loads((ROOT / "vercel.json").read_text())
    assert vercel["builds"][0]["src"] == "api/index.py" and vercel["builds"][0]["use"] == "@vercel/python"
    assert vercel["routes"] == [{"src": "/(.*)", "dest": "/api/index.py"}]          # every address goes through the sign-in
    assert json.loads((ROOT / "cursor-app.json").read_text()) == {"database": "postgres"}
    packages = lambda p: sorted(l.strip() for l in p.read_text().splitlines() if l.strip() and not l.startswith("#"))
    assert packages(ROOT / "requirements.txt") == packages(ROOT / "backend" / "requirements.txt")
    assert not any(w in (ROOT / "requirements.txt").read_text() for w in ("torch", "safetensors", "huggingface", "einops"))
    ignored = (ROOT / ".vercelignore").read_text().splitlines()
    for must in (".env", ".env.*", "backend/.venv/", "backend/.venv-depth/", "backend/.models/", "backend/.vendor/", "eval/"):
        assert must in ignored, must
    assert not any(l.startswith("web/built") for l in ignored)
    assert not (ROOT / "public").exists()                    # nothing published beside the function, without the sign-in


# ---- request sizes under the host's 4.5 MB limit ----------------------------------------------------------------------

def _jpeg_body(edge: int, quality: int = 80, square: bool = True) -> dict:
    """What the web app uploads (a JPEG at this long edge), at its worst: noise, which compresses worst of all."""
    shape = (edge, edge) if square else (edge * 3 // 4, edge)
    img = Image.fromarray(np.random.default_rng(0).integers(0, 256, (*shape, 3), dtype=np.uint8))
    out = io.BytesIO()
    img.save(out, "JPEG", quality=quality)
    return {"media_type": "image/jpeg", "data": base64.b64encode(out.getvalue()).decode()}


def test_a_depth_photo_fits_well_under_the_hosts_limit_and_oversize_is_refused(tmp_path):
    host_limit = 4.5 * 1024 * 1024
    assert HOSTED_MAX_BODY_BYTES < host_limit and HOSTED_MAX_DEPTH_BYTES < HOSTED_MAX_BODY_BYTES
    worst = json.dumps({"image": _jpeg_body(768, 85), "focal_35mm": 26})              # the web app's 768 px, JPEG 0.85, at its worst
    assert len(worst) < HOSTED_MAX_DEPTH_BYTES / 2, len(worst)
    app = TestClient(kit.hosted(tmp_path))
    r = app.post("/api/depth", content=worst, headers={**kit.person(), "content-type": "application/json"})
    assert r.status_code == 503 and r.json()["error"]["code"] == "depth_unavailable"   # past the size check (no relay here)
    big = json.dumps({"image": _jpeg_body(1800, 95), "focal_35mm": 26})
    assert len(big) > HOSTED_MAX_DEPTH_BYTES
    r = app.post("/api/depth", content=big, headers={**kit.person(), "content-type": "application/json"})
    assert r.status_code == 413 and r.json()["error"]["code"] == "too_large"           # the web app then logs without depth


def test_an_analysis_photo_fits_too_and_oversize_is_refused(tmp_path):
    app = TestClient(kit.hosted(tmp_path))
    worst = {**kit.meal_body(), "image": _jpeg_body(1568)}                             # the web app's 1568 px, at its worst
    assert len(json.dumps(worst)) < HOSTED_MAX_BODY_BYTES
    assert app.post("/api/analyze/meal", json=worst, headers=kit.person()).status_code == 200
    huge = {**kit.meal_body(), "image": _jpeg_body(2600, 95)}
    assert len(json.dumps(huge)) > HOSTED_MAX_BODY_BYTES
    r = app.post("/api/analyze/meal", json=huge, headers=kit.person())
    assert r.status_code == 413 and r.json()["error"]["code"] == "too_large"


def test_local_development_keeps_its_own_limits():
    from platewise_api.config import load_settings
    s = load_settings({})
    assert s.max_body_bytes == 8 * 1024 * 1024 and s.max_depth_body_bytes is None


def test_without_its_database_a_copy_refuses_rather_than_skipping_the_sign_in_or_the_limit(tmp_path):
    gone = f"postgresql:///postgres?host={tmp_path}/nowhere&user=test"
    app = TestClient(copy(tmp_path / "a", gone), raise_server_exceptions=False)
    assert app.post("/api/analyze/meal", json=kit.meal_body()).status_code == 401              # the sign-in needs no database
    for path, body in (("/api/depth", kit.depth_body()), ("/api/analyze/meal", kit.meal_body())):
        r = app.post(path, json=body, headers=kit.person())
        assert r.status_code == 500 and r.json() == {"error": {"code": "server_problem"}}, path


def test_without_notifications_pickup_still_comes_from_the_quick_recheck(tmp_path, db, monkeypatch):
    """As behind a pooler in transaction mode, which passes no LISTEN/NOTIFY on: every wait just runs out."""
    import psycopg

    async def silent(self, *, timeout=None, stop_after=None):
        await asyncio.sleep(timeout or 0)
        return
        yield                                                  # (an async generator that never yields)
    monkeypatch.setattr(psycopg.AsyncConnection, "notifies", silent)
    with mac_server() as mac, kit.Server(kit.Platform(copy(tmp_path / "a", db))) as a, kit.Server(kit.Platform(copy(tmp_path / "b", db))) as b:
        relay = start_relay(a.url, monkeypatch, mac.port)
        wait_until(lambda: health(b.url) == "ready")
        for n in range(3):
            r, sent, took = depth(b.url)
            assert r.status_code == 200
            picked = relay.picked[n][1] - sent
            assert picked < 0.5, f"picked up after {picked:.2f} s"        # the 0.25 s re-check, never Sim's 2 s poll
            assert took < 2.0
        relay.stop()


def test_a_photo_left_by_a_stopped_copy_is_swept_at_the_next_relay_poll(db):
    async def go():
        hub = PgHub(PgStore(db), poll_wait_s=0.1)
        conn = await hub.store.connect()
        await conn.execute("INSERT INTO pw_relay_jobs (id, created, body) VALUES ('left-behind', extract(epoch from clock_timestamp()) - 600, '{\"image\": {}}')")
        assert await hub.next() is None                         # too old to hand out...
        n = await (await conn.execute("SELECT count(*) FROM pw_relay_jobs")).fetchone()
        await conn.close()
        assert n[0] == 0                                        # ...and gone from the database
    asyncio.run(go())
