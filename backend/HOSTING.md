# Hosting Platewise as a private Grok Build app

How Web Platewise *would* be hosted away from home, the same way as the Sim. Nothing here is deployed, published or
installed yet: this page says how to run each part when that happens.

```
browser --HTTPS--> hosted app (Grok Build, private)  <--HTTPS, outbound only--  relay on the Mac mini --> Platewise server
                    web/dist + /api, Claude key            long poll /relay/next                       127.0.0.1:8787,
                    in its Secrets                                                                      model on the Apple GPU
```

- **The hosted app** (`platewise_api/hosted/`) serves the built web app (`web/dist`) and `/api` from one origin. It makes
  the Claude calls itself, with the key in its own Secrets. It never loads the depth model.
- **The relay** (`platewise_api/relay/`) runs on the Mac mini. It listens on nothing: it opens a connection out to the
  hosted app and forwards depth requests to the Platewise server on the Mac, which runs the model on the Apple GPU.
- **Local development is unchanged.** `uvicorn --factory platewise_api.app:app` and `npm run dev` work as before, with no
  sign-in. The identity check is only in the hosted app's entry point.

## Who may do what

Grok Build signs every request it lets through to a private app with the header `x-cursor-identity-v2`, a short-lived
RS256 JWT. `hosted/auth.py` is the one place that reads it. It makes the same checks as the Sim's `hosted/auth.py`:

- the signature, against the keys at `<issuer>/keys`;
- the issuer, the audience (this app's id) and the expiry (60 s of tolerance);
- `ver` 2 and `kind`.

Anything else counts as nobody. No plain header can name anyone, and the older `x-cursor-identity` is not read. The code is adapted almost line for line from the Sim's `hosted/auth.py`. The only changes are that it takes the
header values as a list (Starlette) and adds `Identity.is_account()`. The check
runs on **every** request: pages, files, `/api/health`, `POST /api/depth` and `POST /api/analyze/*`.

| Caller | Gets |
| --- | --- |
| no identity, a bad or expired token, or one for another app | 401 (a sign-in note on pages, `{"error": {"code": "not_signed_in"}}` on `/api`) |
| another person, or an unverified address | 403 (`not_allowed`) |
| `ALLOWED_ACCOUNT` (Ian) | the pages and `/api/*`. A POST must come from this origin (`Origin` and `Sec-Fetch-Site` are checked) |
| the relay's key (`kind: key`, `sub` = `RELAY_KEY_ID`) | `POST /relay/next` and `POST /relay/result` only; no page and no API |
| any other key | 403 |

`ALLOWED_ACCOUNT` is compared with the signed `email` (any case of letters) when it holds an `@`, and otherwise with the
signed `sub`, exactly. That is the same rule as the Sim.

## Depth through the relay

The relay keeps one **long poll** open: `POST /relay/next` waits up to 25 s and is answered **the moment** a depth job
arrives. So pickup is immediate, not on the Sim's 2 s poll, and depth still fits in the browser's 5 s. When a poll ends
empty, the relay opens the next one at once. When a job arrives, it hands the job to a worker thread and opens the next
poll before the job is done.

A depth request then takes these steps:

1. The browser sends `POST /api/depth` to the hosted app. The app checks the identity and the rate limit, then queues one
   job.
2. The waiting `/relay/next` returns the job: the image, the focal length, the scale reference and the time left. In the
   tests, pickup takes well under 0.5 s.
3. The relay posts it to `http://127.0.0.1:8787/api/depth` on the Mac, an address fixed in the code. On the Apple GPU this
   takes about 0.2 s p50.
4. The relay posts the answer to `POST /relay/result`. The hosted app checks that it looks like a depth frame and returns it
   to the browser.

**Time budget.** The hosted app waits at most 4.5 s for one job, and the relay gives the Mac at most 4.2 s (less if the job
waited). Both are under the browser's 5 s limit.

**Measured so far: loopback only.** The hosted app, the relay and the Mac's server with the real model on the Apple GPU,
all on one Mac: 30 of 30 requests succeeded, p50 198 ms, p95 246 ms, max 265 ms. That run had no internet and no TLS. The
real path adds the browser's upload to the host, the host-to-Mac hop both ways, and a TLS handshake for each relay
request. It has **not** been measured: after deploying, time a few photos before relying on "inside 5 s".

**Fallback.** Depth never blocks logging:

| Situation | What the browser gets | How fast |
| --- | --- | --- |
| No relay seen in the last 5 s (Mac off, relay stopped) | `depth_unavailable` | at once, no waiting |
| The relay just died (its poll hung up), or it is between two polls | `depth_unavailable` | about 1 s (the pickup grace) |
| Relay up but the Mac's server is down | `depth_unavailable` | quickly |
| The Mac is too slow | `depth_timeout` | within 4.5 s |
| The model's one slot is busy | `depth_busy` | |

The relay counts as seen while a poll is open, or for 5 s after one ended. When no poll is open at that moment, a job
waits only 1 s for the relay's next one; a live relay opens it within milliseconds. A poll whose relay hangs up is ended
within 0.5 s, so a dead relay's poll can't take a job. In every case the web app sizes the portion from the photo alone
("Visual estimate", "Estimated without depth"). Claude's analysis is made by the hosted app, so it still works.

**The depth model never runs on Grok Build.** On a CPU one estimate took about 8 s, past the browser's 5 s. The hosted app
passes the relay-backed depth service to the API, so the model code is never imported there.

**One process, so a container.** The queue of jobs and the waiting long poll meet in the hosted app's memory. So it must
run as **one long-lived server process** (`--workers 1`), in a container: `backend/Dockerfile.hosted`. A serverless
function (the Sim's default) won't work, because the host may start a fresh copy for each request; then the relay's poll
and the browser's request would land in different copies, and depth would always fall back. If the relay's connection
drops just as it was given a job, that one photo times out and falls back. The next one goes through.

**Not verified on the platform yet.** That Grok Build runs exactly one instance of the container, and lets a request stay
open for about 25 s, is assumed from the Sim's container option, not tested. Check both after deploying: `/api/health`
says `"depth": "ready"` only while the relay's poll reaches the same instance as the page.

## Rate limit

The hosted app always has it on (`hosted/ratelimit.py`). The limits are token buckets per signed-in account:

| Calls | Limit |
| --- | --- |
| `POST /api/analyze/*` (Claude, which costs money) | a burst of 10, then 20 a minute, and 300 a day |
| `POST /api/depth` | a burst of 20, then 60 a minute |
| other `/api` | a burst of 120, then 240 a minute |

Over a limit, the answer is `429 {"error": {"code": "rate_limited"}}`. The web app already shows "Too many photos at once.
Wait a moment and try again.", and a depth call simply falls back. Locally the limit is off unless you set
`PLATEWISE_RATE_LIMIT=1`, so the depth benchmark still runs.

## Running the hosted app (later, not now)

The container route: `backend/Dockerfile.hosted`, built from the repository root. It builds `web/dist` in a Node stage,
installs `backend/requirements.txt` only (never `requirements-depth.txt`), and starts one server process. `.dockerignore`
keeps every `.env`, the venvs, the model weights and the eval photos out of the image. As with the Sim's
`hosted/Dockerfile`, Grok Build uses it when it is in the root as `Dockerfile.vercel`, with `vercel.json` set to
`{"framework": "container"}`. Neither file is in the root yet.

Without the container, the steps are:

1. Build the web app: `cd web && npm ci && npm run build` (makes `web/dist`).
2. Install the backend's runtime packages only: `pip install -r backend/requirements.txt`. Never install
   `requirements-depth.txt` there.
3. Set the Secrets in the platform. These are names only; the values go in the platform's Secrets, never in a file or in
   git:

   | Name | What it is |
   | --- | --- |
   | `ANTHROPIC_API_KEY` | the Claude key. Only the hosted app reads it; it is never sent to the browser |
   | `ALLOWED_ACCOUNT` | Ian's account: his address, or his `sub` |
   | `RELAY_KEY_ID` | the `sub` of the relay's Grok Build API key (its id, not the key) |
   | `APP_ORIGIN` | the app's own address, `https://...`, with no path |
   | `PLATEWISE_WEB_DIST` | optional: where `web/dist` is, if not beside `backend/` |

   The platform sets `CURSOR_APP_ID` and `CURSOR_APP_IDENTITY_ISSUER` itself when it publishes the app. Without an app id
   nobody gets in. Until the four required names are set, the app does not start, and the error names only what is
   missing.
4. Run one server process from `backend/`:

   ```bash
   python -m platewise_api.hosted
   ```

   It listens on `HOST` (default `0.0.0.0`) and `PORT` (default `8080`), with one worker. This is the same as
   `uvicorn --factory platewise_api.hosted.app:app --workers 1`.
5. Publish it as a **private** app with only Ian invited.

### Check after deploying

Signed out, or with a made-up identity, every page and API call must say 401 or 403, never 200:

```bash
for p in / /today /assets/x.js /api/health; do curl -s -o /dev/null -w "%{http_code} GET $p\n" -H "x-cursor-identity-v2: you@example.com" https://<the app>$p; done
```

```bash
for p in /api/depth /api/analyze/meal /relay/next /relay/result; do curl -s -o /dev/null -w "%{http_code} POST $p\n" -X POST -H "x-cursor-identity-v2: you@example.com" https://<the app>$p; done
```

`tests/test_hosted_identity.py` checks the same here, for every page and call, with missing, unsigned, badly signed,
expired, wrong-app and other-account tokens.

## The relay on the Mac mini (later, by hand, not as a service)

1. Make a Grok Build API key for the relay, and set `RELAY_KEY_ID` in the hosted app to its id (`sub`).
2. Save the key in the Mac's Keychain. The command asks for the key and does not show it:

   ```bash
   security add-generic-password -U -a "$USER" -s platewise-relay -w
   ```

3. Start the Platewise server on the Mac with depth on (`README.md`, "Server-side depth"). It must be at `127.0.0.1:8787`.
4. Start the relay in the foreground, from `backend/`. Ctrl-C stops it:

   ```bash
   .venv/bin/python -m platewise_api.relay --url https://<the app>
   ```

   It sends the key in `x-cursor-app-token`, which Grok Build turns into the signed identity of a key, as for the Sim's
   relay. When the hosted app can't be reached, it tries again after 1, 2, 5 and 10 s, then every 30 s. Its log has job
   ids, status and time only: never an image, a key or an identity.

The relay only ever forwards a depth request: an image, a focal length and a scale reference. It carries no Claude calls
and no key, and it talks to `127.0.0.1:8787` and the hosted app's `https://` address only. It refuses `http://`, local
names and bare IP addresses. Running it as a login service (launchd) is a later step and is not set up here.
