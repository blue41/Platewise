# Platewise server

A small FastAPI server for the web app. It holds the Claude key and makes
every Claude request the web app needs: meal photo, Food Check, drink photo
and Menu Lens. The browser sends a photo (or menu text) and gets Claude's
answer back; it never sees the key, the prompts or Claude's error messages.

## Running it

```bash
cd backend
python3.13 -m venv .venv
.venv/bin/pip install -r requirements-dev.txt
cp .env.example .env          # then put the key in .env; git ignores it
.venv/bin/uvicorn --factory platewise_api.app:app --host 127.0.0.1 --port 8787
.venv/bin/python -m pytest    # tests; Claude is mocked and the network is blocked
```

Then run the web app (`cd ../web && npm run dev`); it passes `/api` here.

The key comes only from `ANTHROPIC_API_KEY` in the environment or `.env`.
The server ignores `ANTHROPIC_BASE_URL` and any `ant` sign-in on the machine,
so the key only ever goes to `https://api.anthropic.com` (or, for local
testing, to `PLATEWISE_UPSTREAM_URL`). With no key, `/api/health` says
`"configured": false` and the web app shows "Photo analysis isn't set up yet".

## API

- `GET /api/health` returns `{"ok": true, "configured": <bool>}`.
- `POST /api/analyze/{meal|check|drink|menu}` takes
  `{"model": "...", "text": "...", "image": {"media_type": "image/jpeg", "data": "<base64>"}}`
  (no image for `menu`) and returns `{"answer": "<Claude's JSON answer>"}`.

Errors are `{"error": {"code": "..."}}` with one of: `not_configured`,
`invalid_request`, `too_large`, `rate_limited`, `busy`, `server_problem`,
`refused`, `cut_off`, `unreadable`, `timeout`. The web app turns each code into
plain words. Nothing else from Claude or from a crash reaches the browser.

The server, not the browser, sets each request's system prompt, answer schema,
token limit and effort. They come from `platewise_api/contract.json`, which is
generated from the web app's TypeScript core so the prompts have one source:

```bash
cd web && UPDATE_CONTRACT=1 npx vitest run test/contract.test.ts
```

A test on each side fails if the file and the TypeScript drift apart. Models
are limited to the list in the contract. Requests with fallback support use
the API's server-side fallback (`server-side-fallback-2026-07-01`), and drop it
if the account doesn't have the beta.

Logs hold only the request kind, model, outcome, time and Anthropic's request
id: never the photo, the text, Claude's answer, headers or the key.

## Local testing without Claude

`devtools/fake_claude.py` is a stand-in for the Claude API with canned answers:

```bash
.venv/bin/python -m devtools.fake_claude --port 8799
ANTHROPIC_API_KEY=placeholder PLATEWISE_UPSTREAM_URL=http://127.0.0.1:8799 \
  .venv/bin/uvicorn --factory platewise_api.app:app --host 127.0.0.1 --port 8787
curl -X POST localhost:8799/__scenario -d '{"drink": "none"}'   # or {"error": true}, {"delay": 3}
```

## Server-side depth

For photos without LiDAR (iPhone Safari, desktop, most Android phones), the
server estimates metric depth from the photo, and the web app turns it into
portion measurements with the same code it uses for phone depth
(`web/src/core/depth.ts`). The result goes to Claude with the photo.

- `POST /api/depth` takes `{"image", "focal_35mm"?, "reference"?: {"size_cm", "at": {"x", "y"}}}`.
  It returns a 256 px depth map (uint16 mm, base64) with its intrinsics, and
  whether a scale reference calibrated it.
- **Focal length:** the web app reads it from the original photo's EXIF; without it the server assumes a phone's main camera (26 mm equivalent).
- **Calibration:** when a scale reference is marked on the photo, the server finds that object around the mark, measures it in 3D and rescales the depth. It refuses implausible fits (region too small or large, off the edge, or a scale outside 0.6–1.67).
- **Limits:** one estimate at a time. Each request is answered within 4.5 s or returns a `depth_*` error code. The browser gives up after 5 s in any case and sizes the meal by eye, with "Estimated without depth".
- **Cache:** the last 8 photos are kept briefly, so re-asking with a scale reference is quick.
- **Pluggable:** a provider implements `platewise_api/depth/base.py:DepthProvider`. `PLATEWISE_DEPTH` picks one:
  - `da3` (default): the local model below.
  - `stub`: synthetic depth, a clearly labelled test double for demos without the runtime.
  - `off`: no depth.
- **Testing knob:** `PLATEWISE_DEPTH_TEST_DELAY_S` slows every estimate, to see the timeout fallback.
- **The model's name never reaches the browser.** Health reports only `depth: ready | loading | off | unavailable`.

The model runtime lives in its own venv, so the tests and a no-depth server
never install torch. The model is Depth Anything 3, metric large: Hugging Face
`depth-anything/DA3METRIC-LARGE`, Apache-2.0, about 1.3 GB.

```bash
cd backend
python3.13 -m venv .venv-depth
PIP_CACHE_DIR=.cache/pip .venv-depth/bin/pip install -r requirements-depth.txt
PIP_CACHE_DIR=.cache/pip .venv-depth/bin/pip install --no-deps --ignore-requires-python \
  "git+https://github.com/ByteDance-Seed/Depth-Anything-3@3d835ec1a5802d64a8b8b15f817a1ab54809bfe4"
HF_HOME=.models .venv-depth/bin/python -m platewise_api.depth.setup     # weights into backend/.models
HF_HOME=.models PLATEWISE_DEPTH=da3 .venv-depth/bin/uvicorn --factory platewise_api.app:app --host 127.0.0.1 --port 8787
HF_HOME=.models .venv-depth/bin/python -m pytest tests/test_depth_model.py   # the real model (opt-in)
```

- `.venv-depth/`, `.models/`, `.cache/` and `.vendor/` are all gitignored.
- The model package is installed without its own dependency list, which pulls in video, mesh and CUDA extras inference doesn't use.
- `--ignore-requires-python` is needed because the package declares `<=3.13`, which pip reads as excluding 3.13.x.
- At request time the server never downloads anything (`HF_HUB_OFFLINE`).
- Warm-up runs at startup, so the first user photo is fast.
- On an M4 Pro (Apple GPU), the model is ready about 4 s after start. The whole depth step (shrink, upload, estimate, measurements) takes about 0.22 s p50 and 0.36 s p95. See `eval/depth/` for the benchmark and the paired-photo accuracy eval.

## Before it is reachable by anyone else

This local server listens on 127.0.0.1 only. It has no sign-in, and its rate
limit is off unless `PLATEWISE_RATE_LIMIT=1`, so never expose it directly. To
use Platewise away from home, use the hosted app instead: it has Grok Build's
signed sign-in on every request, a rate limit that is always on, and depth
from this Mac through an outbound relay. See [HOSTING.md](HOSTING.md). It is
not deployed yet.
