"""The built web app reaches the hosted function from the repository itself: web/built is committed (as the Sim's pages
are), it is in the Python function's bundle by the builder's own rules, it matches a fresh build, and every file of it is
behind the signed identity check."""

from __future__ import annotations

import fnmatch
import hashlib
import json
import re
import subprocess
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from platewise_api.hosted.app import WEB_DIST, HostedConfig, create_hosted_app

from . import hosting_kit as kit

ROOT = Path(__file__).resolve().parents[2]
BUILT = ROOT / "web" / "built"
DIST = ROOT / "web" / "dist"

#: The default excludes of the Python builder (@vercel/python, packages/python/src/index.ts, packFunctionBundle), which
#: bundles glob('**') of the deployment minus these. Copied from its source, for the check below.
BUILDER_EXCLUDES = ['.git/**', '.gitignore', '**/.vercel/**', '.pnpm-store/**', '**/node_modules/**', '**/.next/**',
                    '**/.nuxt/**', '**/.venv/**', '**/venv/**', '**/__pycache__/**', '**/.mypy_cache/**',
                    '**/.ruff_cache/**', '**/public/**', '**/pnpm-lock.yaml', '**/yarn.lock', '**/package-lock.json']
BUNDLE_LIMIT = 500 * 1024 * 1024        # the documented Python bundle limit, uncompressed


def _excluded(path: str) -> bool:
    for pattern in BUILDER_EXCLUDES:
        bare = pattern.removeprefix("**/").removesuffix("/**")
        if pattern.endswith("/**") and (("/" + bare + "/") in ("/" + path) if pattern.startswith("**/") else path.startswith(bare + "/")):
            return True
        if not pattern.endswith("/**") and (fnmatch.fnmatch(path, pattern) or fnmatch.fnmatch(path.rsplit("/", 1)[-1], bare)):
            return True
    return False


def committed() -> list[str]:
    """What a publish from the repository has: the files in git (with what is staged)."""
    out = subprocess.run(["git", "ls-files", "--cached"], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    return [p for p in out.splitlines() if (ROOT / p).is_file()]


def built_files() -> list[str]:
    return sorted(str(p.relative_to(ROOT)) for p in BUILT.rglob("*") if p.is_file())


def test_the_hosted_function_serves_the_committed_build():
    assert WEB_DIST == BUILT and (BUILT / "index.html").is_file()
    assert "public" not in BUILT.relative_to(ROOT).parts           # a public/ folder is left out of the function


def test_the_built_app_is_committed_and_in_the_function_bundle():
    files = committed()
    missing = [p for p in built_files() if p not in files]
    assert not missing, f"not committed (run npm run build:hosted, then git add web/built): {missing[:5]}"
    bundle = [p for p in files if not _excluded(p)]
    for p in built_files() + ["api/index.py", "vercel.json", "requirements.txt", "backend/platewise_api/hosted/serverless.py",
                              "backend/platewise_api/contract.json"]:
        assert p in bundle, p
    assert not any(p.startswith("web/public/") for p in bundle)     # the builder leaves public/ out: nothing served from there
    assert sum((ROOT / p).stat().st_size for p in bundle) < BUNDLE_LIMIT / 10
    assert not any(re.search(r"(^|/)\.env($|\.)", p) and not p.endswith(".env.example") for p in files)


def test_the_builder_rules_are_read_right():
    assert _excluded("web/public/icon-192.png") and _excluded("web/node_modules/x/y.js") and _excluded("backend/.venv/bin/python")
    assert _excluded(".git/config") and _excluded("web/package-lock.json") and _excluded("backend/platewise_api/__pycache__/a.pyc")
    assert not _excluded("web/built/index.html") and not _excluded("web/built/tesseract/worker.min.js") and not _excluded("api/index.py")


@pytest.mark.skipif(not (DIST / "index.html").is_file(), reason="no fresh build in web/dist (npm run build)")
def test_the_committed_build_matches_a_fresh_build():
    digest = lambda folder: {str(p.relative_to(folder)): hashlib.sha256(p.read_bytes()).hexdigest() for p in folder.rglob("*") if p.is_file()}
    fresh, kept = digest(DIST), digest(BUILT)
    assert fresh == kept, "web/built is out of date: run npm run build:hosted in web/ and commit web/built"


def test_the_text_recognition_files_are_the_ones_it_loads():
    """Menu Lens reads text on the device with Tesseract.js: given a folder, it imports one of the three engine builds by the
    browser's features, each with its WebAssembly inline. Only those, the worker and the English model are kept."""
    ocr = sorted(str(p.relative_to(BUILT / "tesseract")) for p in (BUILT / "tesseract").rglob("*") if p.is_file())
    assert ocr == ["core/tesseract-core-lstm.wasm.js", "core/tesseract-core-relaxedsimd-lstm.wasm.js",
                   "core/tesseract-core-simd-lstm.wasm.js", "lang/eng.traineddata.gz", "worker.min.js"]
    for name in ocr[:3]:
        text = (BUILT / "tesseract" / name).read_bytes()
        assert re.search(rb"[A-Za-z0-9+/=]{1000000,}", text), f"{name} should carry its WebAssembly inline"
        assert b".wasm\"" not in text and b".wasm'" not in text
    ocr_ts = (ROOT / "web" / "src" / "lib" / "ocr.ts").read_text()
    assert "corePath: at('core')" in ocr_ts and "langPath: at('lang')" in ocr_ts and "workerPath: at('worker.min.js')" in ocr_ts
    assert sum(p.stat().st_size for p in BUILT.rglob("*") if p.is_file()) < 16 * 1024 * 1024


def test_every_built_file_is_behind_the_sign_in():
    app = TestClient(create_hosted_app(kit.settings(), kit.auth(), HostedConfig(kit.IAN, kit.RELAY_SUB, kit.ORIGIN), client=kit.AnyClient()))
    for p in built_files():
        path = "/" + str(Path(p).relative_to("web/built"))
        assert app.get(path).status_code == 401, path                                         # signed out
        assert app.get(path, headers=kit.person("someone.else@example.com", sub="u2")).status_code == 403, path
        assert app.get(path, headers=kit.relay_identity()).status_code == 403, path          # the relay's key
        r = app.get(path, headers=kit.person())
        assert r.status_code == 200 and r.content == (ROOT / p).read_bytes(), path
    index = app.get("/", headers=kit.person()).text
    for ref in re.findall(r'(?:src|href)="\./([^"]+)"', index):
        assert app.get("/" + ref, headers=kit.person()).status_code == 200, ref               # what the page asks for is there


def test_vercel_json_is_still_the_sims_and_publishes_nothing_beside_the_function():
    vercel = json.loads((ROOT / "vercel.json").read_text())
    assert vercel == {"version": 2, "builds": [{"src": "api/index.py", "use": "@vercel/python"}],
                      "routes": [{"src": "/(.*)", "dest": "/api/index.py"}]}
    assert not (ROOT / "public").exists()
    ignored = (ROOT / ".vercelignore").read_text().splitlines()
    assert not any(l.startswith("web/built") for l in ignored) and "web/public/" in ignored


def test_vercelignore_drops_nothing_the_function_needs():
    """A publish may apply .vercelignore (the Sim's says its upload leaves those files out): it must keep everything served."""
    out = subprocess.run(["git", "ls-files", "-ci", "--exclude-from=.vercelignore"], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    dropped = out.splitlines()
    needed = [p for p in dropped if p.startswith(("web/built/", "api/", "backend/platewise_api/"))
              or p in ("vercel.json", "cursor-app.json", "requirements.txt", "backend/requirements.txt")]
    assert needed == []
    assert "backend/requirements-depth.txt" in dropped and any(p.startswith("backend/tests/") for p in dropped)


def test_every_built_file_fits_in_one_function_response():
    """Function responses are limited to 4.5 MB (except streamed ones). The largest file is an OCR engine build, 3.9 MB."""
    limit = 4.5 * 1000 * 1000                  # (taken as decimal megabytes, the stricter reading)
    sizes = {p: (ROOT / p).stat().st_size for p in built_files()}
    biggest = max(sizes, key=sizes.get)
    assert sizes[biggest] < limit * 0.95, (biggest, sizes[biggest])
