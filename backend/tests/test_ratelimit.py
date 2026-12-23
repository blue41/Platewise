"""The API rate limit: per caller and per kind of call, always on in the hosted app, off locally unless asked for."""

from __future__ import annotations

from fastapi.testclient import TestClient

from platewise_api.app import create_app
from platewise_api.config import load_settings
from platewise_api.depth import DepthService
from platewise_api.hosted.ratelimit import DEFAULT_RULES, Limiter, Rule, group

from . import hosting_kit as kit


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def test_a_burst_is_allowed_then_refused_then_refilled():
    clock = Clock()
    limits = Limiter({"analyze": (Rule(burst=3, per_minute=6),)}, clock=clock)
    assert [limits.allow("ian", "analyze") for _ in range(4)] == [True, True, True, False]
    clock.t += 10                       # 6 a minute: one back every 10 s
    assert limits.allow("ian", "analyze") and not limits.allow("ian", "analyze")
    clock.t += 600
    assert sum(limits.allow("ian", "analyze") for _ in range(10)) == 3      # never more than the burst


def test_every_bucket_of_a_kind_must_have_room():
    clock = Clock()
    limits = Limiter({"analyze": (Rule(burst=5, per_minute=600), Rule(burst=6, per_minute=0.001))}, clock=clock)
    allowed = 0
    for _ in range(20):
        allowed += limits.allow("ian", "analyze")
        clock.t += 1
    assert allowed == 6                 # the daily-style bucket caps it


def test_callers_and_kinds_are_counted_apart():
    limits = Limiter({"analyze": (Rule(burst=1, per_minute=0.001),), "depth": (Rule(burst=1, per_minute=0.001),)}, clock=Clock())
    assert limits.allow("ian", "analyze") and not limits.allow("ian", "analyze")
    assert limits.allow("someone", "analyze") and limits.allow("ian", "depth") and limits.allow("ian", "unlisted")


def test_which_requests_are_limited():
    assert group("POST", "/api/analyze/meal") == "analyze" and group("POST", "/api/depth") == "depth"
    assert group("GET", "/api/health") == "other" and group("GET", "/") is None and group("POST", "/relay/next") is None
    analyze, = DEFAULT_RULES["analyze"][:1]
    assert analyze.burst >= 5 and DEFAULT_RULES["depth"][0].per_minute >= 30     # room for normal use


def test_the_hosted_app_limits_analysis_per_account(tmp_path):
    limits = Limiter({"analyze": (Rule(burst=2, per_minute=0.001),), "depth": (Rule(burst=1, per_minute=0.001),)}, clock=Clock())
    claude = kit.AnyClient()
    app = TestClient(kit.hosted(tmp_path, limiter=limits, client=claude))
    codes = [app.post("/api/analyze/meal", json=kit.meal_body(), headers=kit.person()).status_code for _ in range(3)]
    assert codes == [200, 200, 429] and claude.calls == 2           # Claude is not called once over the limit
    r = app.post("/api/analyze/drink", json=kit.meal_body(), headers=kit.person())
    assert r.status_code == 429 and r.json() == {"error": {"code": "rate_limited"}}
    # Depth over its limit is a plain 429: the web app logs with the visual estimate.
    assert app.post("/api/depth", json=kit.depth_body(), headers=kit.person()).status_code == 503       # no relay: falls back
    assert app.post("/api/depth", json=kit.depth_body(), headers=kit.person()).status_code == 429
    # Pages are not limited, and a refused caller never reaches the limit.
    assert all(app.get("/", headers=kit.person()).status_code == 200 for _ in range(5))
    assert app.post("/api/analyze/meal", json=kit.meal_body()).status_code == 401


def test_the_hosted_app_has_the_limit_on_by_default(tmp_path):
    app = TestClient(kit.hosted(tmp_path))
    codes = [app.post("/api/analyze/meal", json=kit.meal_body(), headers=kit.person()).status_code for _ in range(DEFAULT_RULES["analyze"][0].burst + 1)]
    assert codes[-1] == 429 and set(codes[:-1]) == {200}


def test_local_development_is_unlimited_unless_turned_on():
    local = TestClient(create_app(kit.settings(), client=kit.AnyClient(), depth=DepthService(None)))
    assert {local.post("/api/analyze/meal", json=kit.meal_body()).status_code for _ in range(15)} == {200}
    assert load_settings({"PLATEWISE_RATE_LIMIT": "1"}).rate_limit and not load_settings({}).rate_limit
    on = TestClient(create_app(kit.settings(rate_limit=True), client=kit.AnyClient(), depth=DepthService(None)))
    assert 429 in {on.post("/api/analyze/meal", json=kit.meal_body()).status_code for _ in range(15)}
