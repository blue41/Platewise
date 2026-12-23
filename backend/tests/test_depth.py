"""Server-side depth: the endpoint, the provider interface, calibration, deadlines and failures.

Everything here runs on the synthetic stub provider (no model, no torch). The
real model has its own opt-in test in test_depth_model.py.
"""

import base64
import io
import json
import math
import time

import numpy as np
import pytest
from fastapi.testclient import TestClient
from PIL import Image

from platewise_api.app import create_app
from platewise_api.config import Settings
from platewise_api.depth import DepthEstimate, DepthService
from platewise_api.depth.base import DEFAULT_FOCAL_35MM, focal_pixels
from platewise_api.depth.calibrate import calibrate, find_reference
from platewise_api.depth.service import OUTPUT_LONG_EDGE, Reference
from platewise_api.depth.stub import StubDepthProvider, synthetic_scene

MODEL_WORDS = ("da3", "depth anything", "depth-anything", "dinov2", "metric-large", "metric large", "stub", "synthetic", "torch")


def settings() -> Settings:
    return Settings(api_key=None, upstream_url="http://127.0.0.1:9", max_retries=0, timeout_s=5.0, max_body_bytes=8_000_000, depth="off")


def service(provider=None, **kw) -> DepthService:
    svc = DepthService(provider if provider is not None else StubDepthProvider(), **kw)
    svc.start(background=False)
    return svc


def client(svc: DepthService | None = None) -> TestClient:
    return TestClient(create_app(settings(), client=None, depth=svc or service()))


def jpeg(rgb: np.ndarray) -> str:
    out = io.BytesIO()
    Image.fromarray(rgb).save(out, "JPEG", quality=95)
    return base64.b64encode(out.getvalue()).decode()


def photo(w=640, h=480, colour=(150, 120, 90)) -> np.ndarray:
    return np.full((h, w, 3), colour, np.uint8)


def body(rgb=None, **extra) -> dict:
    return {"image": {"media_type": "image/jpeg", "data": jpeg(photo() if rgb is None else rgb)}, **extra}


def decode(frame: dict) -> np.ndarray:
    mm = np.frombuffer(base64.b64decode(frame["depth_mm"]), dtype="<u2").reshape(frame["height"], frame["width"])
    return mm.astype(np.float32) / 1000


# MARK: The endpoint


def test_health_reports_depth_state():
    assert client().get("/api/health").json()["depth"] == "ready"
    assert TestClient(create_app(settings(), client=None, depth=DepthService(None))).get("/api/health").json()["depth"] == "off"


def test_meal_photo_gets_a_metric_depth_frame():
    r = client().post("/api/depth", json=body(focal_35mm=26))
    assert r.status_code == 200
    data = r.json()
    frame = data["frame"]
    assert max(frame["width"], frame["height"]) == OUTPUT_LONG_EDGE
    assert frame["width"] / frame["height"] == pytest.approx(640 / 480, rel=0.02)
    depth = decode(frame)
    # The synthetic table is 40 cm away at the centre, raised by the mound.
    assert 0.3 < float(np.median(depth)) < 0.6
    assert frame["fx"] == pytest.approx(focal_pixels(26, frame["width"], frame["height"]), rel=0.01)
    assert frame["cx"] == pytest.approx(frame["width"] / 2, abs=1)
    assert data["calibration"] == {"applied": False}
    assert isinstance(data["ms"], int)


def test_drink_photo_portrait_keeps_its_orientation():
    r = client().post("/api/depth", json=body(photo(480, 800, (40, 90, 160))))
    frame = r.json()["frame"]
    assert frame["height"] == OUTPUT_LONG_EDGE and frame["width"] < frame["height"]


def test_focal_length_changes_the_intrinsics_and_defaults_to_a_phone_camera():
    a = client().post("/api/depth", json=body(focal_35mm=52)).json()["frame"]
    b = client().post("/api/depth", json=body()).json()["frame"]
    assert a["fx"] == pytest.approx(2 * b["fx"], rel=0.01)
    assert b["fx"] == pytest.approx(focal_pixels(DEFAULT_FOCAL_35MM, b["width"], b["height"]), rel=0.01)


@pytest.mark.parametrize("bad", [
    {},
    {"image": {"media_type": "image/jpeg", "data": "not base64!!"}},
    {"image": {"media_type": "text/html", "data": "aGk="}},
    body(focal_35mm=2),
    body(focal_35mm="26"),
    body(reference={"size_cm": 8.56}),
    body(reference={"size_cm": 8.56, "at": {"x": 2, "y": 0.5}}),
    body(reference={"size_cm": 500, "at": {"x": 0.5, "y": 0.5}}),
    body(model="anything"),
])
def test_rejects_bad_requests(bad):
    r = client().post("/api/depth", json=bad)
    assert r.status_code == 400 and r.json() == {"error": {"code": "invalid_request"}}


def test_an_unreadable_image_is_invalid():
    r = client().post("/api/depth", json={"image": {"media_type": "image/jpeg", "data": base64.b64encode(b"not a jpeg").decode()}})
    assert r.json() == {"error": {"code": "invalid_request"}}


# MARK: Failures and the deadline (the web app falls back to "Estimated without depth")


def test_depth_off_or_unavailable_is_a_plain_code():
    off = TestClient(create_app(settings(), client=None, depth=DepthService(None)))
    assert off.post("/api/depth", json=body()).json() == {"error": {"code": "depth_off"}}

    class Missing(StubDepthProvider):
        def load(self):
            from platewise_api.depth import DepthUnavailable
            raise DepthUnavailable("torch is not installed")

    r = client(service(Missing())).post("/api/depth", json=body())
    assert r.status_code == 503 and r.json() == {"error": {"code": "depth_unavailable"}}


def test_a_slow_model_times_out_within_the_deadline():
    import asyncio

    from platewise_api.depth import DepthFailed

    svc = service(StubDepthProvider(delay_s=1.0), deadline_s=0.3)
    image = base64.b64decode(jpeg(photo()))

    async def timed():
        started = time.monotonic()
        with pytest.raises(DepthFailed) as failure:
            await svc.estimate(image, 26.0, None)
        return time.monotonic() - started, failure.value.code

    elapsed, code = asyncio.run(timed())
    assert code == "depth_timeout"
    assert elapsed < 0.5  # answers at the deadline, not when the model finishes
    r = client(service(StubDepthProvider(delay_s=1.0), deadline_s=0.3)).post("/api/depth", json=body())
    assert r.status_code == 504 and r.json() == {"error": {"code": "depth_timeout"}}


def test_the_real_deadline_is_under_the_browsers_five_seconds():
    from platewise_api.depth.service import DEADLINE_S

    assert DEADLINE_S < 5


def test_a_busy_model_falls_back_instead_of_queueing_past_the_deadline():
    svc = service(StubDepthProvider(delay_s=0.8), deadline_s=0.4)
    c = client(svc)
    assert c.post("/api/depth", json=body()).json() == {"error": {"code": "depth_timeout"}}
    # The first estimate still holds the model; a different photo can't get it in time.
    r = c.post("/api/depth", json=body(photo(colour=(10, 200, 10))))
    assert r.json()["error"]["code"] in ("depth_busy", "depth_timeout")


def test_a_model_error_is_depth_failed():
    r = client(service(StubDepthProvider(fail=True))).post("/api/depth", json=body())
    assert r.status_code == 502 and r.json() == {"error": {"code": "depth_failed"}}


def test_repeat_requests_for_the_same_photo_reuse_the_estimate():
    provider = StubDepthProvider(delay_s=0.3)
    c = client(service(provider, deadline_s=2))
    same = body()
    c.post("/api/depth", json=same)
    started = time.monotonic()
    assert c.post("/api/depth", json=same).status_code == 200
    assert time.monotonic() - started < 0.25


def test_no_response_names_the_model_or_provider():
    responses = [
        client().post("/api/depth", json=body(focal_35mm=26)).text,
        client().get("/api/health").text,
        client(service(StubDepthProvider(fail=True))).post("/api/depth", json=body()).text,
        client(service(StubDepthProvider(delay_s=1), deadline_s=0.2)).post("/api/depth", json=body()).text,
    ]
    for text in responses:
        frame_free = json.dumps({k: v for k, v in json.loads(text).items() if k != "frame"}).lower()
        for word in MODEL_WORDS:
            assert word not in frame_free


# MARK: Scale-reference calibration


def card_photo(w=1024, h=768, focal35=26.0, at=(0.72, 0.7), size=(0.0856, 0.054)):
    """A grey table with a red card lying on it, drawn to match the stub's synthetic scene."""
    f = focal_pixels(focal35, w, h)
    depth = synthetic_scene(w, h, f)
    t = math.radians(30)
    n = np.array([0.0, -math.sin(t), -math.cos(t)])
    u = (at[0] * w - w / 2) / f, (at[1] * h - h / 2) / f
    ray = np.array([u[0], u[1], 1.0])
    centre = ray * float(depth[int(at[1] * h), int(at[0] * w)])
    e1 = np.array([1.0, 0.0, 0.0])
    e2 = np.cross(n, e1)
    corners = [centre + sx * size[0] / 2 * e1 + sy * size[1] / 2 * e2 for sx, sy in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
    pixels = np.array([[p[0] / p[2] * f + w / 2, p[1] / p[2] * f + h / 2] for p in corners])
    ys, xs = np.mgrid[0:h, 0:w]
    inside = np.ones((h, w), bool)
    for i in range(4):
        (x0, y0), (x1, y1) = pixels[i], pixels[(i + 1) % 4]
        cross = (x1 - x0) * (ys - y0) - (y1 - y0) * (xs - x0)
        inside &= cross >= 0 if i == 0 else inside
        inside &= ((x1 - x0) * (ys - y0) - (y1 - y0) * (xs - x0)) >= 0
    if inside.mean() < 1e-4:  # wound the other way
        inside = np.ones((h, w), bool)
        for i in range(4):
            (x0, y0), (x1, y1) = pixels[i], pixels[(i + 1) % 4]
            inside &= ((x1 - x0) * (ys - y0) - (y1 - y0) * (xs - x0)) <= 0
    rgb = np.full((h, w, 3), 128, np.uint8)
    rgb[inside] = (200, 30, 40)
    return rgb


def test_calibration_measures_a_card_at_its_true_size():
    rgb = card_photo()
    est = StubDepthProvider(size=1024).estimate(rgb, 26.0)
    result = calibrate(rgb, est, (0.72, 0.7), 0.0856)
    assert result.applied
    assert result.scale == pytest.approx(1.0, abs=0.05)


@pytest.mark.parametrize("error", [0.8, 1.25])
def test_calibration_corrects_a_wrong_scale(error):
    rgb = card_photo()
    est = StubDepthProvider(size=1024, scale=error).estimate(rgb, 26.0)
    result = calibrate(rgb, est, (0.72, 0.7), 0.0856)
    assert result.applied
    assert result.scale * error == pytest.approx(1.0, abs=0.05)


def test_calibration_through_the_endpoint_rescales_the_depth():
    rgb = card_photo()
    wrong = service(StubDepthProvider(scale=1.25))
    plain = client(wrong).post("/api/depth", json=body(rgb, focal_35mm=26)).json()
    ref = {"size_cm": 8.56, "at": {"x": 0.72, "y": 0.7}}
    fixed = client(wrong).post("/api/depth", json=body(rgb, focal_35mm=26, reference=ref)).json()
    assert fixed["calibration"]["applied"] is True
    assert fixed["calibration"]["scale"] == pytest.approx(0.8, abs=0.05)
    ratio = float(np.median(decode(fixed["frame"]))) / float(np.median(decode(plain["frame"])))
    assert ratio == pytest.approx(0.8, abs=0.05)


def test_calibration_refuses_a_reference_it_cannot_find():
    rgb = photo(1024, 768, (128, 128, 128))  # nothing but table: the region floods the whole photo
    est = StubDepthProvider(size=1024).estimate(rgb, 26.0)
    result = calibrate(rgb, est, (0.5, 0.5), 0.0856)
    assert not result.applied and "photo" in result.reason


def test_calibration_refuses_an_implausible_scale():
    rgb = card_photo()
    est = StubDepthProvider(size=1024).estimate(rgb, 26.0)
    assert not calibrate(rgb, est, (0.72, 0.7), 0.30).applied  # "the card is 30 cm long"


def test_find_reference_stays_on_the_object():
    rgb = card_photo()
    mask = find_reference(rgb, (0.72, 0.7))
    assert 0.001 < mask.mean() < 0.05
    assert (rgb[mask] == (200, 30, 40)).all(axis=1).mean() > 0.95


def test_the_stub_is_labelled_as_synthetic():
    assert "synthetic" in StubDepthProvider.name and "not a model" in StubDepthProvider.name


def test_the_estimate_shape_matches_its_intrinsics():
    est: DepthEstimate = StubDepthProvider().estimate(photo(), 26.0)
    assert est.width == 256 and est.height == 192 and est.cx == 128
