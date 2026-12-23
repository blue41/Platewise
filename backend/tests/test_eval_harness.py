"""The paired-photo eval harness (eval/depth/run_eval.py) is ready before any photos exist:
clear messages when the folder or manifest is missing, and every manifest problem found
up front, before a server or Claude is involved. No photos here: tiny generated images only."""

from __future__ import annotations

import importlib.util
import json
import shutil
import sys
from pathlib import Path

import pytest
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
EVAL = ROOT / "eval" / "depth"
spec = importlib.util.spec_from_file_location("run_eval", EVAL / "run_eval.py")
run_eval = importlib.util.module_from_spec(spec)
spec.loader.exec_module(run_eval)


def tiny_image(path: Path) -> None:
    Image.new("RGB", (32, 24), (180, 150, 120)).save(path)


def example_in(folder: Path) -> Path:
    """manifest.example.json, with small stand-in files for everything it names."""
    folder.mkdir(parents=True, exist_ok=True)
    manifest = json.loads((EVAL / "manifest.example.json").read_text())
    for item in manifest["items"]:
        tiny_image(folder / item["photo"])
        (folder / item["lidar_geometry"]).write_text('{"raisedVolumeMl": 450, "maxHeightCm": 4.5}')
    shutil.copy(EVAL / "manifest.example.json", folder / "manifest.json")
    return folder / "manifest.json"


def run_main(monkeypatch, *argv: str) -> None:
    monkeypatch.setattr(sys, "argv", ["run_eval.py", *argv])
    run_eval.main()


def test_default_manifest_is_the_gitignored_pairs_folder():
    assert run_eval.DEFAULT_MANIFEST == EVAL / "pairs" / "manifest.json"
    assert "eval/depth/pairs/" in (ROOT / ".gitignore").read_text()


def test_missing_pairs_folder_says_what_to_do(tmp_path, monkeypatch):
    with pytest.raises(SystemExit) as e:
        run_main(monkeypatch, str(tmp_path / "pairs" / "manifest.json"))
    assert "No paired photos yet" in str(e.value) and "manifest.example.json" in str(e.value)


def test_missing_manifest_says_what_to_do(tmp_path, monkeypatch):
    with pytest.raises(SystemExit) as e:
        run_main(monkeypatch, str(tmp_path / "manifest.json"), "--check")
    assert "No manifest at" in str(e.value)


def test_invalid_json_is_reported(tmp_path, monkeypatch):
    (tmp_path / "manifest.json").write_text("{not json")
    with pytest.raises(SystemExit) as e:
        run_main(monkeypatch, str(tmp_path / "manifest.json"), "--check")
    assert "not valid JSON" in str(e.value)


def test_example_manifest_format_passes_once_its_files_exist(tmp_path, monkeypatch, capsys):
    path = example_in(tmp_path / "pairs")
    errors, warnings = run_eval.validate(run_eval.load_manifest(path), path.parent)
    assert errors == []
    assert any("at least 15" in w for w in warnings)
    run_main(monkeypatch, str(path), "--check")  # no server needed
    out = json.loads(capsys.readouterr().out)
    assert out["ok"] and out["items"] == 3 and out["with_lidar_estimate"] == 3 and out["with_kitchen_scale_truth"] == 2


def test_missing_files_are_listed_before_any_server_call(tmp_path, monkeypatch):
    shutil.copy(EVAL / "manifest.example.json", tmp_path / "manifest.json")
    with pytest.raises(SystemExit) as e:
        run_main(monkeypatch, str(tmp_path / "manifest.json"), "--server", "http://127.0.0.1:9")
    msg = str(e.value)
    assert "photo not found" in msg and "lidar_geometry not found" in msg and "Can't reach" not in msg


@pytest.mark.parametrize("change, expected", [
    ({"kind": "salad"}, '"kind" must be one of'),
    ({"lidar_estimate": {"volume_ml": 300}}, 'positive "grams"'),
    ({"truth": {"volume_ml": 300}}, 'positive "weight_g"'),
    ({"reference": {"kind": "coin", "coin": "dime", "at": {"x": 0.5, "y": 0.5}}}, '"coin" must be one of'),
    ({"reference": {"kind": "card", "at": {"x": 1.5, "y": 0.5}}}, '"at" needs x and y between 0 and 1'),
    ({"reference": {"kind": "plate", "at": {"x": 0.5, "y": 0.5}}}, 'needs "diameter_cm"'),
    ({"photo": "01-camera.heic"}, "JPEG or PNG"),
])
def test_bad_entries_are_named(tmp_path, change, expected):
    path = example_in(tmp_path)
    manifest = run_eval.load_manifest(path)
    if change.get("photo", "").endswith(".heic"):
        (tmp_path / change["photo"]).write_bytes(b"heic")
    manifest["items"][0] |= change
    errors, _ = run_eval.validate(manifest, tmp_path)
    assert any(expected in e and e.startswith("01-pasta-plate") for e in errors), errors


def test_drink_needs_ml_not_grams(tmp_path):
    path = example_in(tmp_path)
    manifest = run_eval.load_manifest(path)
    manifest["items"][2]["lidar_estimate"] = {"grams": 350}
    errors, _ = run_eval.validate(manifest, tmp_path)
    assert any('03-iced-latte: lidar_estimate needs a positive "volume_ml"' in e for e in errors)


def test_duplicate_ids_and_bad_lidar_file(tmp_path):
    path = example_in(tmp_path)
    manifest = run_eval.load_manifest(path)
    manifest["items"][1]["id"] = "01-pasta-plate"
    (tmp_path / "01-lidar.json").write_text('{"volume": 450}')
    errors, _ = run_eval.validate(manifest, tmp_path)
    assert any("duplicate id" in e for e in errors)
    assert any('needs a number "raisedVolumeMl"' in e for e in errors)


def test_unreachable_server_is_a_clear_message(tmp_path, monkeypatch):
    path = example_in(tmp_path)
    with pytest.raises(SystemExit) as e:
        run_main(monkeypatch, str(path), "--server", "http://127.0.0.1:9")
    assert "Can't reach the Platewise server" in str(e.value)


def test_kitchen_scale_and_lidar_comparisons_are_kept():
    """The design: final g/mL vs the LiDAR path is primary; kitchen-scale truth is scored when given."""
    src = (EVAL / "run_eval.py").read_text()
    for key in ("estimate_vs_lidar (primary)", "visual_only_vs_lidar (baseline)", "geometry_volume_vs_lidar",
                "estimate_vs_kitchen_scale", "lidar_vs_kitchen_scale"):
        assert key in src
    assert run_eval.verdict([0.1] * 15)["meets_bar"] is True
    assert run_eval.verdict([0.1] * 14)["meets_bar"] is False
    assert run_eval.verdict([0.1] * 10 + [0.3] * 5)["meets_bar"] is False  # only 67% within 25%
