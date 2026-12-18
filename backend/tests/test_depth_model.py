"""The real depth model, end to end. Opt-in: needs the depth runtime and weights.

    HF_HOME=.models .venv-depth/bin/python -m pytest tests/test_depth_model.py

Skipped in the normal test venv, which has no torch.
"""

import base64
import io
import os
import time
from pathlib import Path

import numpy as np
import pytest

torch = pytest.importorskip("torch")
pytest.importorskip("depth_anything_3")

from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

from platewise_api.app import create_app  # noqa: E402
from platewise_api.config import Settings  # noqa: E402
from platewise_api.depth import DepthService  # noqa: E402
from platewise_api.depth.da3 import Da3MetricProvider  # noqa: E402

SAMPLES = Path(__file__).resolve().parents[1] / ".vendor/depth-anything-3/assets/examples/SOH"
os.environ.setdefault("HF_HOME", str(Path(__file__).resolve().parents[1] / ".models"))


@pytest.fixture(scope="module")
def provider():
    p = Da3MetricProvider()
    try:
        p.load()
    except Exception as e:  # no weights downloaded
        pytest.skip(f"depth model not available: {e}")
    return p


def sample() -> np.ndarray:
    path = SAMPLES / "000.png"
    if not path.exists():
        pytest.skip("sample photo not present")
    return np.asarray(Image.open(path).convert("RGB"))


def test_real_model_gives_plausible_metric_depth(provider):
    est = provider.estimate(sample(), 26.0)
    assert max(est.width, est.height) == 504 and est.width % 14 == 0 and est.height % 14 == 0
    d = est.depth_m
    assert np.isfinite(d).all() and (d > 0).all()
    assert 0.3 < float(np.median(d)) < 30  # an indoor scene, in metres


def test_metric_depth_follows_the_focal_length(provider):
    rgb = sample()
    near = provider.estimate(rgb, 26.0)
    tele = provider.estimate(rgb, 52.0)
    ratio = float(np.median(tele.depth_m) / np.median(near.depth_m))
    assert ratio == pytest.approx(2.0, rel=0.02)


def test_warm_latency_is_well_under_the_budget(provider):
    rgb = sample()
    provider.estimate(rgb, 26.0)
    started = time.perf_counter()
    for _ in range(5):
        provider.estimate(rgb, 26.0)
    assert (time.perf_counter() - started) / 5 < 1.0


def test_endpoint_with_the_real_model(provider):
    svc = DepthService(provider)
    svc.state = "ready"  # already loaded by the fixture
    app = TestClient(create_app(Settings(None, "http://127.0.0.1:9", 0, 5.0, 8_000_000, "off"), client=None, depth=svc))
    out = io.BytesIO()
    Image.fromarray(sample()).save(out, "JPEG", quality=85)
    r = app.post("/api/depth", json={"image": {"media_type": "image/jpeg", "data": base64.b64encode(out.getvalue()).decode()}, "focal_35mm": 26})
    assert r.status_code == 200
    frame = r.json()["frame"]
    assert max(frame["width"], frame["height"]) == 256
