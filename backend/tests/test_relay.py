"""The depth relay, end to end on loopback: a browser's POST /api/depth to the hosted app, the relay on "the Mac" picking
it up at once over its long poll, the Mac's own Platewise server (test depth provider) answering, and the frame coming
back inside the 5 s. And when the Mac or the relay is down, depth falls back at once and Claude still answers."""

from __future__ import annotations

import asyncio
import threading
import time

import httpx
import pytest

from platewise_api.app import create_app
from platewise_api.depth import DepthService
from platewise_api.depth.stub import StubDepthProvider
from platewise_api.hosted.relay_hub import RelayHub
from platewise_api.relay import relay as relay_mod
from platewise_api.relay.relay import HostClient, Relay

from . import hosting_kit as kit


def mac_server(**stub):
    svc = DepthService(StubDepthProvider(**stub))
    svc.start(background=False)
    return kit.Server(create_app(kit.settings(), client=None, depth=svc))


class Stack:
    """The hosted app behind the stand-in platform, and a relay pointed at it."""

    def __init__(self, tmp, monkeypatch, mac_port: int, hub: RelayHub | None = None):
        monkeypatch.setattr(relay_mod, "PLAIN_HTTP_HOSTS", ("127.0.0.1",))
        monkeypatch.setattr(relay_mod, "LOCAL_PORT", mac_port)
        self.hub = hub or RelayHub(poll_wait_s=1.0)      # (short, so the test servers shut down quickly)
        self.claude = kit.AnyClient('{"dish": "soup"}')
        self.host = kit.Server(kit.Platform(kit.hosted(tmp, hub=self.hub, client=self.claude)))
        self.relay: Relay | None = None

    def __enter__(self):
        self.host.__enter__()
        return self

    def start_relay(self):
        self.relay = Relay(HostClient(self.host.url, kit.RELAY_KEY))
        self.thread = threading.Thread(target=self.relay.run, daemon=True)
        self.thread.start()
        deadline = time.monotonic() + 5
        while self.hub.polls_open == 0:
            assert time.monotonic() < deadline, "the relay never opened its long poll"
            time.sleep(0.01)

    def stop_relay(self):
        self.relay.stop()
        self.thread.join(1)

    def __exit__(self, *exc):
        if self.relay:
            self.relay.stop()
        self.host.__exit__(*exc)

    def depth(self) -> tuple[httpx.Response, float, float]:
        sent = time.monotonic()
        r = httpx.post(self.host.url + "/api/depth", json=kit.depth_body(), headers=kit.person(), timeout=10)
        return r, sent, time.monotonic() - sent

    def analyze(self) -> httpx.Response:
        return httpx.post(self.host.url + "/api/analyze/meal", json=kit.meal_body(), headers=kit.person(), timeout=10)


def test_the_relay_picks_up_a_depth_request_at_once_and_it_comes_back_inside_5_s(tmp_path, monkeypatch):
    with mac_server() as mac, Stack(tmp_path, monkeypatch, mac.port) as s:
        s.start_relay()
        assert httpx.get(s.host.url + "/api/health", headers=kit.person()).json()["depth"] == "ready"
        for n in range(3):                                   # one after another, each picked up at once
            r, sent, took = s.depth()
            assert r.status_code == 200, r.text
            body = r.json()
            assert set(body["frame"]) == {"width", "height", "fx", "fy", "cx", "cy", "depth_mm"} and body["calibration"] == {"applied": False}
            picked = s.relay.picked[n][1] - sent
            assert picked < 0.5, f"picked up after {picked:.2f} s"      # Sim's poll would be up to 2 s
            assert took < 2.0, f"took {took:.2f} s"
        assert s.hub.polls_open == 1                         # straight back to waiting


def test_a_long_poll_that_ends_empty_is_opened_again_at_once(tmp_path, monkeypatch):
    with mac_server() as mac, Stack(tmp_path, monkeypatch, mac.port, RelayHub(poll_wait_s=0.2)) as s:
        s.start_relay()
        time.sleep(0.7)                                       # several empty polls
        r, sent, took = s.depth()
        assert r.status_code == 200 and took < 1.5


def test_two_photos_at_once_both_go_through(tmp_path, monkeypatch):
    with mac_server(delay_s=0.3) as mac, Stack(tmp_path, monkeypatch, mac.port) as s:
        s.start_relay()
        out = []
        threads = [threading.Thread(target=lambda: out.append(s.depth())) for _ in range(2)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        codes = sorted(r.status_code for r, _, _ in out)
        # The Mac's model has one slot: the second either waits its turn or is told it's busy, never hangs.
        assert codes[0] == 200 and codes[1] in (200, 503) and all(took < 5 for _, _, took in out)


def test_no_relay_means_the_visual_estimate_at_once_and_claude_still_answers(tmp_path, monkeypatch):
    with Stack(tmp_path, monkeypatch, kit.free_port()) as s:
        r, _, took = s.depth()
        assert r.status_code == 503 and r.json() == {"error": {"code": "depth_unavailable"}} and took < 1.0
        a = s.analyze()
        assert a.status_code == 200 and a.json() == {"answer": '{"dish": "soup"}'}


def test_a_relay_that_stopped_is_noticed_and_depth_falls_back(tmp_path, monkeypatch):
    hub = RelayHub(seen_for_s=0.3, poll_wait_s=1.0)
    with mac_server() as mac, Stack(tmp_path, monkeypatch, mac.port, hub) as s:
        s.start_relay()
        assert s.depth()[0].status_code == 200
        s.stop_relay()
        deadline = time.monotonic() + 5                        # its open poll ends; then it isn't seen any more
        while hub.connected:
            assert time.monotonic() < deadline
            time.sleep(0.05)
        r, _, took = s.depth()
        assert r.status_code == 503 and r.json()["error"]["code"] == "depth_unavailable" and took < 1.0
        assert s.analyze().status_code == 200


def test_the_relay_up_but_the_macs_server_down_falls_back_quickly(tmp_path, monkeypatch):
    with Stack(tmp_path, monkeypatch, kit.free_port()) as s:        # nothing listens on the Mac's port
        s.start_relay()
        r, _, took = s.depth()
        assert r.status_code == 503 and r.json()["error"]["code"] == "depth_unavailable" and took < 2.0
        assert s.analyze().status_code == 200


def test_a_slow_mac_times_out_under_the_browsers_5_s(tmp_path, monkeypatch):
    with mac_server(delay_s=2.5) as mac, Stack(tmp_path, monkeypatch, mac.port, RelayHub(deadline_s=1.0, poll_wait_s=1.0)) as s:
        s.start_relay()
        r, _, took = s.depth()
        assert r.status_code == 504 and r.json()["error"]["code"] == "depth_timeout"
        assert took < 2.0


def test_the_real_deadline_is_under_5_s():
    from platewise_api.hosted import relay_hub
    assert relay_hub.DEADLINE_S <= 4.5 and relay_mod.MAX_LOCAL_S < relay_hub.DEADLINE_S


# ---- the pieces --------------------------------------------------------------------------------------------------

def test_the_hub_hands_a_job_to_a_waiting_poll_immediately():
    async def go():
        hub = RelayHub(poll_wait_s=5)
        poll = asyncio.create_task(hub.next())
        await asyncio.sleep(0.05)
        job = asyncio.create_task(hub.run({"image": {"media_type": "image/jpeg", "data": "x"}}))
        t0 = time.monotonic()
        got = await poll
        assert time.monotonic() - t0 < 0.05 and got["image"]["data"] == "x" and got["left_ms"] > 4000
        assert hub.deliver(got["id"], 200, {"ok": 1})
        assert (await job) == {"status": 200, "body": {"ok": 1}}
        assert not hub.deliver(got["id"], 200, {})          # an answer is taken once
    asyncio.run(go())


def test_the_hub_skips_jobs_the_browser_gave_up_on():
    async def go():
        hub = RelayHub(deadline_s=0.1, poll_wait_s=0.3, seen_for_s=60)
        hub.last_seen = time.monotonic()
        from platewise_api.depth import DepthFailed
        with pytest.raises(DepthFailed):
            await hub.run({"image": {}})                      # nobody picked it up within 0.1 s
        assert await hub.next() is None                       # and it is not handed out late
    asyncio.run(go())


def test_the_relay_forwards_only_depth_requests():
    sent = []

    class Host:
        def post(self, path, body, timeout):
            sent.append(body)
            return {}

    asked = []
    relay = Relay(Host(), depth=lambda req, timeout: (asked.append(req), (200, {"frame": {}}))[1])
    jid = "a" * 32
    relay.handle({"id": jid, "left_ms": 4000, "image": {"media_type": "image/jpeg", "data": "x"}, "path": "/api/analyze/meal"})
    assert asked == [] and sent[-1]["status"] == 400                       # anything more than a depth request: refused
    relay.handle({"id": jid, "left_ms": 4000, "image": {"media_type": "image/jpeg", "data": "x"}, "focal_35mm": 26})
    assert asked == [{"image": {"media_type": "image/jpeg", "data": "x"}, "focal_35mm": 26}] and sent[-1]["status"] == 200
    relay.handle({"id": jid, "left_ms": 100, "image": {}})                  # too late to be worth it
    relay.handle({"id": "../x", "left_ms": 4000, "image": {}})              # not an id
    assert len(asked) == 1 and len(sent) == 2


def test_the_relay_only_talks_https_to_a_public_name():
    for url in ("http://platewise.example.com", "https://127.0.0.1", "https://localhost", "https://mac.local",
                "https://platewise.example.com/path", "https://user:pw@platewise.example.com"):
        with pytest.raises(ValueError):
            HostClient(url, "k")
    with pytest.raises(ValueError):
        HostClient("https://platewise.example.com", "")
    assert "k" not in repr(HostClient("https://platewise.example.com", "secret-key-value"))
    assert (relay_mod.LOCAL_HOST, relay_mod.LOCAL_PORT) == ("127.0.0.1", 8787)


def test_the_relay_keeps_trying_when_the_hosted_app_is_down(monkeypatch):
    monkeypatch.setattr(relay_mod, "PLAIN_HTTP_HOSTS", ("127.0.0.1",))
    monkeypatch.setattr(relay_mod, "RETRY_S", (0.01,))
    relay = Relay(HostClient(f"http://127.0.0.1:{kit.free_port()}", kit.RELAY_KEY))
    t = threading.Thread(target=relay.run, daemon=True)
    t.start()
    time.sleep(0.2)
    assert t.is_alive()                                        # it does not give up or crash
    relay.stop()
    t.join(2)
    assert not t.is_alive()


def _open_poll_then_hang_up(url: str, hub: RelayHub) -> None:
    """A relay that dies mid-poll: its connection closes without a word."""
    import socket as _s
    from urllib.parse import urlsplit
    u = urlsplit(url)
    c = _s.create_connection((u.hostname, u.port))
    c.sendall((f"POST /relay/next HTTP/1.1\r\nHost: {u.hostname}\r\nContent-Type: application/json\r\n"
               f"x-cursor-app-token: {kit.RELAY_KEY}\r\nContent-Length: 2\r\n\r\n{{}}").encode())
    deadline = time.monotonic() + 5
    while hub.polls_open == 0:
        assert time.monotonic() < deadline, "the poll never opened"
        time.sleep(0.01)
    c.close()


def test_a_relay_that_dies_mid_poll_is_noticed_within_a_second_and_its_poll_takes_no_job(tmp_path, monkeypatch):
    hub = RelayHub()                                            # the real windows: 25 s poll, 5 s seen, 1 s grace
    with Stack(tmp_path, monkeypatch, kit.free_port(), hub) as s:
        _open_poll_then_hang_up(s.host.url, hub)
        deadline = time.monotonic() + 3
        while hub.polls_open:
            assert time.monotonic() < deadline, "the dead relay's poll was never ended"
            time.sleep(0.05)
        assert hub.connected                                    # seen moments ago...
        r, _, took = s.depth()                                  # ...but nothing picks the job up: falls back in about 1 s
        assert r.status_code == 503 and r.json()["error"]["code"] == "depth_unavailable" and took < 2.0
        assert s.analyze().status_code == 200


def test_a_job_waits_out_the_gap_between_two_polls():
    async def go():
        hub = RelayHub(pickup_grace_s=1.0)
        hub.last_seen = time.monotonic()                        # a live relay, between two polls
        job = asyncio.create_task(hub.run({"image": {}}))
        await asyncio.sleep(0.2)
        got = await hub.next(0.5)                               # its next poll arrives
        hub.deliver(got["id"], 200, {"ok": 1})
        assert (await job)["status"] == 200
    asyncio.run(go())
