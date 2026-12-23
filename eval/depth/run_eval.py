"""Paired-photo accuracy eval: server depth vs native iPhone LiDAR.

Each item in the manifest is one plate, bowl or drink captured two ways from
the same spot: once with the Platewise iOS app (LiDAR) and once as a standard
photo. The harness runs the standard photo through exactly what the web app
does (server depth -> depth.ts -> prompt -> Claude) and compares it with the
LiDAR numbers. See README.md for the capture checklist and the manifest format.

    # Check the manifest and its files first (no server, no Claude)
    backend/.venv/bin/python eval/depth/run_eval.py --check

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
DEFAULT_MANIFEST = HERE / "pairs" / "manifest.json"
KINDS = ("plate", "bowl", "drink")
PHOTO_TYPES = (".jpg", ".jpeg", ".png")


class ManifestError(SystemExit):
    """A clear, one-screen reason the eval can't start (no traceback)."""


def load_manifest(path: Path) -> dict:
    """Read the manifest, or explain exactly what's missing."""
    if not path.parent.is_dir():
        raise ManifestError(
            f"No paired photos yet: {path.parent} doesn't exist.\n"
            f"Create it, add the photos and LiDAR files, and copy {HERE / 'manifest.example.json'} to {path}.\n"
            f"See {HERE / 'README.md'} (Capture checklist)."
        )
    if not path.is_file():
        raise ManifestError(
            f"No manifest at {path}.\n"
            f"Copy {HERE / 'manifest.example.json'} there and fill in one entry per item. See {HERE / 'README.md'}."
        )
    try:
        manifest = json.loads(path.read_text())
    except json.JSONDecodeError as e:
        raise ManifestError(f"{path} is not valid JSON: {e}")
    if not isinstance(manifest, dict) or not isinstance(manifest.get("items"), list):
        raise ManifestError(f'{path} needs an "items" list (see manifest.example.json).')
    return manifest


def validate(manifest: dict, base: Path) -> tuple[list[str], list[str]]:
    """(errors, warnings) for the manifest and the files it names. Errors stop the run."""
    errors: list[str] = []
    warnings: list[str] = []
    items = manifest["items"]
    if not items:
        errors.append("The manifest has no items.")
    seen: set[str] = set()
    for n, item in enumerate(items, 1):
        if not isinstance(item, dict):
            errors.append(f"item {n}: not an object")
            continue
        name = str(item.get("id") or f"item {n}")
        bad = lambda msg: errors.append(f"{name}: {msg}")
        if not item.get("id"):
            bad('missing "id"')
        elif name in seen:
            bad("duplicate id")
        seen.add(name)
        kind = item.get("kind")
        if kind not in KINDS:
            bad(f'"kind" must be one of {", ".join(KINDS)} (got {kind!r})')
        drink = kind == "drink"

        photo = item.get("photo")
        if not photo:
            bad('missing "photo"')
        elif not (base / photo).is_file():
            bad(f"photo not found: {base / photo}")
        elif (base / photo).suffix.lower() not in PHOTO_TYPES:
            bad(f"photo must be JPEG or PNG (export HEIC as JPEG, keeping its metadata): {photo}")
        else:
            try:
                with Image.open(base / photo) as img:
                    img.verify()
                with Image.open(base / photo) as img:
                    if not (item.get("focal_35mm") or focal_35mm(img)):
                        warnings.append(f"{name}: no focal length in the photo's EXIF and none in the manifest; the server will assume 26 mm")
            except Exception as e:
                bad(f"can't read photo {photo}: {e}")

        lidar_file = item.get("lidar_geometry")
        if not lidar_file:
            warnings.append(f"{name}: no lidar_geometry, so it is left out of geometry_volume_vs_lidar")
        elif not (base / lidar_file).is_file():
            bad(f"lidar_geometry not found: {base / lidar_file}")
        else:
            try:
                lidar = json.loads((base / lidar_file).read_text())
                if not isinstance(lidar, dict) or not isinstance(lidar.get("raisedVolumeMl"), (int, float)):
                    bad(f'{lidar_file} needs a number "raisedVolumeMl"')
            except json.JSONDecodeError as e:
                bad(f"{lidar_file} is not valid JSON: {e}")

        want_est = "volume_ml" if drink else "grams"
        est = item.get("lidar_estimate")
        if est is None:
            warnings.append(f"{name}: no lidar_estimate, so it is left out of the primary comparison (estimate_vs_lidar)")
        elif not isinstance(est, dict) or not isinstance(est.get(want_est), (int, float)) or est[want_est] <= 0:
            bad(f'lidar_estimate needs a positive "{want_est}" for a {kind}')

        want_truth = "volume_ml" if drink else "weight_g"
        truth = item.get("truth")
        if truth is not None and (not isinstance(truth, dict) or not isinstance(truth.get(want_truth), (int, float)) or truth[want_truth] <= 0):
            bad(f'truth needs a positive "{want_truth}" for a {kind}')

        ref = item.get("reference")
        if ref is not None:
            rkind = ref.get("kind") if isinstance(ref, dict) else None
            if rkind not in ("card", "coin", "plate", "custom"):
                bad('reference "kind" must be card, coin, plate or custom')
            else:
                if rkind == "coin" and ref.get("coin") not in COINS_MM:
                    bad(f'reference "coin" must be one of {", ".join(COINS_MM)}')
                if rkind == "plate" and not isinstance(ref.get("diameter_cm"), (int, float)):
                    bad('a plate reference needs "diameter_cm"')
                if rkind == "custom" and not isinstance(ref.get("size_cm"), (int, float)):
                    bad('a custom reference needs "size_cm"')
                at = ref.get("at")
                if at is None:
                    warnings.append(f"{name}: reference has no \"at\", so the server won't calibrate with it (Claude still sees it)")
                elif not (isinstance(at, dict) and all(isinstance(at.get(k), (int, float)) and 0 <= at[k] <= 1 for k in ("x", "y"))):
                    bad('reference "at" needs x and y between 0 and 1 (fractions of the photo)')
    if 0 < len(items) < MIN_ITEMS:
        warnings.append(f"{len(items)} items: the bar needs at least {MIN_ITEMS}, so meets_bar will be false")
    return errors, warnings


def summary(manifest: dict) -> dict:
    items = manifest["items"]
    count = lambda pred: sum(1 for i in items if isinstance(i, dict) and pred(i))
    return {
        "items": len(items),
        "plates": count(lambda i: i.get("kind") == "plate"),
        "bowls": count(lambda i: i.get("kind") == "bowl"),
        "drinks": count(lambda i: i.get("kind") == "drink"),
        "with_lidar_estimate": count(lambda i: i.get("lidar_estimate") is not None),
        "with_kitchen_scale_truth": count(lambda i: i.get("truth") is not None),
        "with_scale_reference": count(lambda i: i.get("reference") is not None),
    }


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
    parser.add_argument("manifest", nargs="?", default=str(DEFAULT_MANIFEST), help="default: eval/depth/pairs/manifest.json")
    parser.add_argument("--check", action="store_true", help="only check the manifest and its files; no server, no Claude")
    parser.add_argument("--server", default="http://127.0.0.1:8787")
    parser.add_argument("--with-claude", action="store_true", help="also run the full analysis through Claude (needs the server's key)")
    parser.add_argument("--out", help="write per-item results as JSON")
    args = parser.parse_args()

    manifest_path = Path(args.manifest)
    manifest = load_manifest(manifest_path)
    base = manifest_path.parent
    errors, warnings = validate(manifest, base)
    for w in warnings:
        print(f"warning: {w}", file=sys.stderr)
    if errors:
        raise ManifestError("Fix the manifest first:\n  " + "\n  ".join(errors))
    if args.check:
        print(json.dumps({"manifest": str(manifest_path), "ok": True, **summary(manifest)}, indent=2))
        return

    results = []
    with httpx.Client(timeout=200) as http:
        try:
            health = http.get(f"{args.server}/api/health").json()
        except httpx.HTTPError as e:
            sys.exit(f"Can't reach the Platewise server at {args.server} ({e}). Start it with depth on: backend/README.md, \"Server-side depth\".")
        if health.get("depth") != "ready":
            sys.exit(f"Server depth is not ready: {health}")
        if args.with_claude and not health.get("configured"):
            sys.exit("--with-claude needs the server's Claude key set up (health says configured: false).")
        pipe = Pipeline()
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
