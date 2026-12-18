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

## Before it is reachable by anyone else

It listens on 127.0.0.1 only. It has no sign-in and no rate limit, so anyone
who could reach it could spend the key. Add both before hosting it.
