"""Paired-photo accuracy eval: server depth vs native iPhone LiDAR.

Each item in the manifest is one plate, bowl or drink captured two ways from
the same spot: once with the Platewise iOS app (LiDAR) and once as a standard
photo. The harness runs the standard photo through exactly what the web app
does (server depth -> depth.ts -> prompt -> Claude) and compares it with the
LiDAR numbers. See README.md for the capture checklist and the manifest format.

    # Geometry only (no Claude, no key needed): server depth volume vs LiDAR volume
    backend/.venv/bin/python eval/depth/run_eval.py eval/depth/pairs/manifest.json

    # Also end to end (grams / mL through Claude; the server needs its key)
    backend/.venv/bin/python eval/depth/run_eval.py eval/depth/pairs/manifest.json --with-claude

The pass bar (spec, Phase 2): median error within ±20% of LiDAR and at least
75% of items within ±25%, on at least 15 items.
"""

from __future__ import annotations

import argparse
import base64
import io
import json
import statistics
import subprocess
import sys
from pathlib import Path

import httpx
from PIL import Image, ImageOps

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DEPTH_EDGE, CLAUDE_EDGE = 768, 1568  # the sizes the web app uploads
CARD_CM = 8.56
COINS_MM = {"loonie": 26.5, "toonie": 28, "quarter": 23.9, "euro1": 23.25, "pound1": 23.43}
MIN_ITEMS, MEDIAN_BAR, WITHIN, SHARE_BAR = 15, 0.20, 0.25, 0.75


class Pipeline:
    """The web app's own code, through a long-lived Node process."""

    def __init__(self) -> None:
        self.proc = subprocess.Popen(
            ["node", "--experimental-transform-types", "--no-warnings", "--import", str(HERE / "register.mjs"), str(HERE / "pipeline.mjs")],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, cwd=ROOT,
        )

    def __call__(self, **req) -> dict:
        self.proc.stdin.write(json.dumps(req) + "\n")
        self.proc.stdin.flush()
        out = json.loads(self.proc.stdout.readline())
        if "error" in out:
            raise RuntimeError(out["error"])
        return out

    def close(self) -> None:
        self.proc.stdin.close()
        self.proc.wait(timeout=10)


def upload(img: Image.Image, edge: int) -> str:
    s = edge / max(img.size)
    small = img.resize((round(img.width * s), round(img.height * s)), Image.LANCZOS) if s < 1 else img
    out = io.BytesIO()
    small.save(out, "JPEG", quality=85)
    return base64.b64encode(out.getvalue()).decode()


def focal_35mm(img: Image.Image) -> float | None:
    """FocalLengthIn35mmFilm from EXIF, as the web app reads it."""
    try:
        value = img.getexif().get_ifd(0x8769).get(0xA405)
        return float(value) if value and 8 <= float(value) <= 300 else None
    except Exception:
        return None


def reference_for(item: dict) -> tuple[dict | None, dict | None]:
    """(depth API reference, web MarkedReference) from the manifest's reference, if any."""
    ref = item.get("reference")
    if not ref:
        return None, None
    kind, at = ref["kind"], ref.get("at")
    size = {"card": CARD_CM, "coin": COINS_MM.get(ref.get("coin", ""), 0) / 10, "plate": ref.get("diameter_cm"), "custom": ref.get("size_cm")}[kind]
    marked = {"reference": {"card": {"kind": "card"}, "coin": {"kind": "coin", "coin": ref.get("coin")},
                            "plate": {"kind": "plate", "diameterCm": ref.get("diameter_cm")},
                            "custom": {"kind": "custom", "label": ref.get("label", ""), "sizeCm": ref.get("size_cm")}}[kind]}
    if at:
        marked["at"] = at
    return ({"size_cm": size, "at": at} if at and size else None), marked


def error(estimate: float | None, truth: float | None) -> float | None:
    if estimate is None or not truth:
        return None
    return (estimate - truth) / truth


def verdict(errors: list[float]) -> dict:
    if not errors:
        return {"n": 0}
    absolute = [abs(e) for e in errors]
    median = statistics.median(absolute)
    share = sum(a <= WITHIN for a in absolute) / len(absolute)
    return {
        "n": len(errors),
        "median_abs_error": round(median, 3),
        "within_25pct": round(share, 3),
        "meets_bar": len(errors) >= MIN_ITEMS and median <= MEDIAN_BAR and share >= SHARE_BAR,
        "enough_items": len(errors) >= MIN_ITEMS,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest")
    parser.add_argument("--server", default="http://127.0.0.1:8787")
    parser.add_argument("--with-claude", action="store_true", help="also run the full analysis through Claude (needs the server's key)")
    parser.add_argument("--out", help="write per-item results as JSON")
    args = parser.parse_args()

    manifest_path = Path(args.manifest)
    manifest = json.loads(manifest_path.read_text())
    base = manifest_path.parent
    pipe = Pipeline()
    results = []
    with httpx.Client(timeout=200) as http:
        health = http.get(f"{args.server}/api/health").json()
        if health.get("depth") != "ready":
            sys.exit(f"Server depth is not ready: {health}")
        for item in manifest["items"]:
            img = ImageOps.exif_transpose(Image.open(base / item["photo"]))
            focal = item.get("focal_35mm") or focal_35mm(img)
            rgb = img.convert("RGB")
            depth_ref, marked = reference_for(item)
            row = {"id": item["id"], "kind": item["kind"], "focal_35mm": focal}
            r = http.post(f"{args.server}/api/depth", json={
                "image": {"media_type": "image/jpeg", "data": upload(rgb, DEPTH_EDGE)},
                **({"focal_35mm": focal} if focal else {}),
                **({"reference": depth_ref} if depth_ref else {}),
            })
            geometry = None
            if r.status_code == 200:
                body = r.json()
                row["calibrated"] = body["calibration"]["applied"]
                geometry = pipe(op="geometry", frame=body["frame"], calibrated=row["calibrated"])["geometry"]
            else:
                row["depth_error"] = r.json().get("error", {}).get("code")
            row["server_volume_ml"] = geometry and geometry["raisedVolumeMl"]
            row["server_max_height_cm"] = geometry and geometry["maxHeightCm"]

            lidar = json.loads((base / item["lidar_geometry"]).read_text()) if item.get("lidar_geometry") else None
            row["lidar_volume_ml"] = lidar and lidar.get("raisedVolumeMl")
            row["geometry_error"] = error(row["server_volume_ml"], row["lidar_volume_ml"])

            if args.with_claude:
                kind = "drink" if item["kind"] == "drink" else "meal"
                photo = upload(rgb, CLAUDE_EDGE)
                for label, geo in (("depth", geometry), ("visual", None)):
                    text = pipe(op="text", kind=kind, geometry=geo, reference=marked)["text"]
                    a = http.post(f"{args.server}/api/analyze/{kind}", json={"text": text, "image": {"media_type": "image/jpeg", "data": photo}})
                    if a.status_code != 200:
                        row[f"{label}_error_code"] = a.json().get("error", {}).get("code")
                        continue
                    decoded = pipe(op="decode", kind=kind, answer=a.json()["answer"])
                    row[f"{label}_estimate"] = decoded.get("volume_ml") if kind == "drink" else decoded.get("grams")
                truth_lidar = item.get("lidar_estimate", {}).get("volume_ml" if item["kind"] == "drink" else "grams")
                truth_scale = item.get("truth", {}).get("volume_ml" if item["kind"] == "drink" else "weight_g")
                row["lidar_estimate"] = truth_lidar
                row["error_vs_lidar"] = error(row.get("depth_estimate"), truth_lidar)
                row["visual_error_vs_lidar"] = error(row.get("visual_estimate"), truth_lidar)
                row["error_vs_scale"] = error(row.get("depth_estimate"), truth_scale)
                row["lidar_error_vs_scale"] = error(truth_lidar, truth_scale)
            results.append(row)
            print(json.dumps(row))
    pipe.close()

    pick = lambda key, kinds=None: [r[key] for r in results if r.get(key) is not None and (kinds is None or r["kind"] in kinds)]
    report = {
        "items": len(results),
        "depth_failed": [r["id"] for r in results if r.get("server_volume_ml") is None],
        "geometry_volume_vs_lidar": verdict(pick("geometry_error")),
    }
    if args.with_claude:
        report |= {
            "estimate_vs_lidar (primary)": verdict(pick("error_vs_lidar")),
            "meals_vs_lidar": verdict(pick("error_vs_lidar", ("plate", "bowl"))),
            "drinks_vs_lidar": verdict(pick("error_vs_lidar", ("drink",))),
            "visual_only_vs_lidar (baseline)": verdict(pick("visual_error_vs_lidar")),
            "estimate_vs_kitchen_scale": verdict(pick("error_vs_scale")),
            "lidar_vs_kitchen_scale": verdict(pick("lidar_error_vs_scale")),
        }
    print(json.dumps(report, indent=2))
    if args.out:
        Path(args.out).write_text(json.dumps({"report": report, "items": results}, indent=2))


if __name__ == "__main__":
    main()
