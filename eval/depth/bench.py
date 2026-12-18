"""Depth latency benchmark: the whole browser-side depth step, end to end.

For each run it does what the web app does: shrinks the photo to 768 px and
encodes a JPEG, POSTs it to /api/depth, and turns the answer into portion
measurements with web/src/core/depth.ts (through geometry.mjs). Every run
changes the image bytes slightly so the server's cache can't help.

    backend/.venv/bin/python eval/depth/bench.py --server http://127.0.0.1:8787 --runs 20 photos/*.jpg

Prints p50/p95 for the whole step and for each part, and writes the raw numbers
as JSON with --out.
"""

from __future__ import annotations

import argparse
import base64
import io
import json
import statistics
import subprocess
import sys
import time
from pathlib import Path

import httpx
from PIL import Image

HERE = Path(__file__).resolve().parent
UPLOAD_EDGE = 768


def prepare(img: Image.Image, nonce: int) -> str:
    s = UPLOAD_EDGE / max(img.size)
    small = img.resize((round(img.width * s), round(img.height * s)), Image.LANCZOS) if s < 1 else img.copy()
    # A small corner patch coloured from the run number: unique bytes, so the server's cache never answers.
    small.paste(((nonce * 37) % 256, (nonce * 101) % 256, (nonce * 211) % 256), (0, 0, 16, 16))
    out = io.BytesIO()
    small.save(out, "JPEG", quality=85)
    return base64.b64encode(out.getvalue()).decode()


def pct(values: list[float], p: float) -> float:
    ordered = sorted(values)
    k = (len(ordered) - 1) * p
    lo, hi = int(k), min(int(k) + 1, len(ordered) - 1)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (k - lo)


def summary(values: list[float]) -> dict:
    return {"n": len(values), "p50": round(pct(values, 0.5)), "p95": round(pct(values, 0.95)), "max": round(max(values)), "mean": round(statistics.fmean(values))}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("photos", nargs="+")
    parser.add_argument("--server", default="http://127.0.0.1:8787")
    parser.add_argument("--runs", type=int, default=20, help="runs per photo")
    parser.add_argument("--focal", type=float, default=26.0)
    parser.add_argument("--out")
    args = parser.parse_args()

    rows, frames = [], []
    with httpx.Client(timeout=10) as client:
        health = client.get(f"{args.server}/api/health").json()
        if health.get("depth") != "ready":
            sys.exit(f"Server depth is not ready: {health}")
        nonce = 0
        for path in args.photos:
            img = Image.open(path).convert("RGB")
            for run in range(args.runs):
                nonce += 1
                t0 = time.perf_counter()
                data = prepare(img, nonce)
                t1 = time.perf_counter()
                r = client.post(f"{args.server}/api/depth", json={"image": {"media_type": "image/jpeg", "data": data}, "focal_35mm": args.focal})
                t2 = time.perf_counter()
                ok = r.status_code == 200
                body = r.json()
                rows.append({"photo": Path(path).name, "run": run, "ok": ok, "code": None if ok else body["error"]["code"],
                             "prepare_ms": (t1 - t0) * 1000, "http_ms": (t2 - t1) * 1000, "server_ms": body.get("ms")})
                if ok:
                    frames.append({"id": len(rows) - 1, "frame": body["frame"]})

    # Geometry with the web app's own code, as the browser runs it.
    node = subprocess.run(["node", str(HERE / "geometry.mjs")], input="\n".join(json.dumps(f) for f in frames),
                          capture_output=True, text=True, check=True)
    for line in node.stdout.splitlines():
        g = json.loads(line)
        rows[g["id"]]["geometry_ms"] = g["ms"]
        rows[g["id"]]["has_geometry"] = g["geometry"] is not None

    done = [r for r in rows if r["ok"]]
    for r in done:
        r["total_ms"] = r["prepare_ms"] + r["http_ms"] + r.get("geometry_ms", 0)
    first = [r for r in done if r["run"] == 0]
    result = {
        "server": args.server,
        "photos": [Path(p).name for p in args.photos],
        "runs_per_photo": args.runs,
        "requests": len(rows),
        "failed": [r for r in rows if not r["ok"]],
        "end_to_end_ms": summary([r["total_ms"] for r in done]),
        "first_run_per_photo_ms": summary([r["total_ms"] for r in first]),
        "parts_ms": {k: summary([r[k] for r in done if r.get(k) is not None]) for k in ("prepare_ms", "http_ms", "server_ms", "geometry_ms")},
        "over_5s": sum(r["total_ms"] > 5000 for r in done),
        "server_cache_hits": sum(1 for r in done if (r["server_ms"] or 0) < 20),
        "with_geometry": sum(bool(r.get("has_geometry")) for r in done),
    }
    print(json.dumps({k: v for k, v in result.items() if k != "failed"} | {"failed": len(result["failed"])}, indent=2))
    if args.out:
        Path(args.out).write_text(json.dumps({**result, "rows": rows}, indent=2))


if __name__ == "__main__":
    main()
